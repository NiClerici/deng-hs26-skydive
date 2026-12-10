import os
import pandas as pd
import datetime

from pathlib import Path
from zoneinfo import ZoneInfo
from dotenv import load_dotenv
from opensky_api import OpenSkyApi
from sqlalchemy import URL, create_engine, text
from gcs_writer import write_parquet


TZ = ZoneInfo("Europe/Zurich")
DROPZONES_CSV = Path(__file__).resolve().parent.parent / "data" / "swiss_dropzones.csv"

load_dotenv()
api = OpenSkyApi(client_id=os.getenv("CLIENT_ID"),client_secret=os.getenv("CLIENT_SECRET"))

# Explicit schema = contract with downstream. An empty day (winter) still gets typed
# columns, so every Parquet file in raw/flights/ has the same schema for BigQuery.
FLIGHT_SCHEMA = {
    "dropzone_id": "string", "icao24": "string", "callsign": "string",
    "DepartureAirport": "string", "ArrivalAirport": "string", "Duration": "Int64",
}

def upsert(connection, table, df, keys):
    """Insert rows; rows whose keys already exist are updated."""
    columns = ", ".join(df.columns)
    values = ", ".join(f":{c}" for c in df.columns)
    updates = ", ".join(f"{c} = EXCLUDED.{c}" for c in df.columns if c not in keys)
    connection.execute(
        text(f"INSERT INTO public.{table} ({columns}) VALUES ({values}) "
             f"ON CONFLICT ({', '.join(keys)}) DO UPDATE SET {updates}"),
        df.to_dict("records"),
    )


def load_flight_data(day):
    dropzones_df = pd.read_csv(DROPZONES_CSV, usecols=["dz_id","name"],index_col=False)

    day_03 = datetime.datetime.combine(day, datetime.time(3, 0, 0), tzinfo=TZ)
    day_23 = datetime.datetime.combine(day, datetime.time(23, 0, 0), tzinfo=TZ)

    flight_history = {
        "date": [],"dropzone_id":[],"icao24": [],"callsign": [],"DepartureAirport": [],
        "ArrivalAirport": [],"Duration": []
        }

    for index,dz in dropzones_df.iterrows():
        icao = dz["dz_id"]
        name = dz["name"]
        print("Dropzone: ",name)

        departures = api.get_departures_by_airport(icao,int(day_03.timestamp()),int(day_23.timestamp())-1)
        # The client returns [] for "no flights" (HTTP 404) and None when the request failed
        # (429 rate limit, 5xx). Raise on None so Prefect retries instead of writing an empty day.
        if departures is None:
            raise RuntimeError(f"OpenSky request failed for {icao} on {day} (rate limit or server error)")

        for flight in departures:
            flight_history["date"].append(pd.Timestamp(flight.firstSeen, unit="s", tz="UTC"))
            flight_history["icao24"].append(flight.icao24)
            flight_history["callsign"].append((flight.callsign or "").strip())
            flight_history["dropzone_id"].append(icao)
            flight_history["DepartureAirport"].append(icao)
            flight_history["ArrivalAirport"].append(flight.estArrivalAirport)
            flight_history["Duration"].append(flight.lastSeen - flight.firstSeen)

    return pd.DataFrame(flight_history)

       
def ingest_flight_history(flight_history: pd.DataFrame, connection):

    flight_history = flight_history.rename(columns={
        "date": "timestamp",
        "icao24": "icao24",
        "callsign": "callsign",
        "DepartureAirport": "departure_airport",
        "ArrivalAirport": "arrival_airport",
        "Duration": "duration",
    })

    if flight_history.empty:
        print("no flights for this day")
        return

    # Postgres (local dev) stores UTC without time zone, like the backfilled history
    # (the jumpability SQL converts flight_history from UTC to Zurich time)
    flight_history["timestamp"] = flight_history["timestamp"].dt.tz_convert("UTC").dt.tz_localize(None)

    upsert(connection, "flight_history", flight_history, ("dropzone_id", "timestamp", "icao24"))
    print(f"Loaded {len(flight_history):,} rows into flight_history.")

def to_gcs(day):
    """Departures of one Zurich day -> raw/flights/dt=YYYY-MM-DD/flights.parquet.

    The file is written even when there were no flights: it proves the day was loaded.
    A rerun of the same day replaces the file (idempotent).
    """
    df = load_flight_data(day).astype(FLIGHT_SCHEMA)
    df["date"] = pd.to_datetime(df["date"], utc=True)
    return write_parquet(df, f"raw/flights/dt={day:%Y-%m-%d}/flights.parquet", source="opensky")

def main(day=None):
    """Local development only: load one day of flights into Postgres."""
    if day is None:
        day = datetime.datetime.now(TZ).date() - datetime.timedelta(days=1)
    url = URL.create(
        "postgresql+psycopg", host=os.environ.get("POSTGRES_HOST", "postgres"),
        port=int(os.environ.get("POSTGRES_PORT", 5432)), database=os.environ["POSTGRES_DB"],
        username=os.environ["POSTGRES_USER"], password=os.environ["POSTGRES_PASSWORD"],
    )
    engine = create_engine(url, connect_args={"connect_timeout": 10}, hide_parameters=True)
    try:
            # One transaction: either all rows are loaded or nothing changes
            with engine.begin() as connection:
                connection.execute(text("SET LOCAL lock_timeout = '10s'"))
                ingest_flight_history(load_flight_data(day), connection)
    finally:    
            engine.dispose()

if __name__ == "__main__":
   main()
