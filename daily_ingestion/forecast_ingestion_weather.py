from datetime import date
from pathlib import Path
from sqlalchemy import URL, create_engine, text

import os
import openmeteo_requests as omr
import pandas as pd

from gcs_writer import write_parquet


openmeteo = omr.Client()

FORECAST_URL = "https://api.open-meteo.com/v1/forecast"
HISTORY_URL = "https://historical-forecast-api.open-meteo.com/v1/forecast"

DROPZONES_CSV = Path(__file__).resolve().parent.parent / "data" / "swiss_dropzones.csv"

TZ = "Europe/Zurich"

# Order matters: hourly.Variables(i) comes back in this order
VARIABLES = ["temperature_2m", "wind_speed_10m", "wind_gusts_10m", "cloud_cover_low",
             "precipitation", "visibility", "wind_speed_850hPa", "wind_speed_700hPa"]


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


def fetch_hourly(url, extra_params=None):
    """Hourly weather for every dropzone from an Open-Meteo endpoint.

    Shared by the forecast (FORECAST_URL) and the history (HISTORY_URL, with
    start_date / end_date). `date` stays in UTC as the API sends it.
    """
    dropzones_df = pd.read_csv(DROPZONES_CSV, usecols=["dz_id", "name", "lat", "lon"])
    frames = []

    for _, row in dropzones_df.iterrows():
        print(f"Dropzone: {row['name']} ({row['lat']}, {row['lon']})")
        params = {
            "latitude": row["lat"],
            "longitude": row["lon"],
            "hourly": VARIABLES,
            "timezone": TZ,  # aligns the requested days with Zurich midnight
            **(extra_params or {}),
        }
        response = openmeteo.weather_api(url, params=params)[0]
        hourly = response.Hourly()

        data = {
            "date": pd.date_range(
                start=pd.to_datetime(hourly.Time(), unit="s", utc=True),
                end=pd.to_datetime(hourly.TimeEnd(), unit="s", utc=True),
                freq=pd.Timedelta(seconds=hourly.Interval()),
                inclusive="left",
            )
        }
        for i, name in enumerate(VARIABLES):
            # float64 everywhere, so every Parquet file has the same schema
            data[name] = hourly.Variables(i).ValuesAsNumpy().astype("float64")
        data["dropzone_id"] = row["dz_id"]
        frames.append(pd.DataFrame(data))

    return pd.concat(frames, ignore_index=True)


def get_weather():
    """7-day forecast for all dropzones (UTC timestamps)."""
    return fetch_hourly(FORECAST_URL)


def get_weather_history(start: date, end: date):
    """Archived hourly forecasts between start and end (inclusive, Zurich dates)."""
    return fetch_hourly(HISTORY_URL, {"start_date": f"{start:%Y-%m-%d}", "end_date": f"{end:%Y-%m-%d}"})


def to_gcs(run_date: date):
    """Forecast of this run -> raw/weather_forecast/run_date=YYYY-MM-DD/.

    One file per run: older forecasts stay in the lake, a rerun of the same day replaces its file.
    """
    df = get_weather()
    if df.empty:
        raise RuntimeError("Open-Meteo returned no forecast data")
    return write_parquet(df, f"raw/weather_forecast/run_date={run_date:%Y-%m-%d}/forecast.parquet",
                         source="open-meteo-forecast")


def history_to_gcs(start: date, end: date):
    """History start..end -> one file per Zurich day: raw/weather_history/dt=YYYY-MM-DD/.

    One API call per dropzone for the whole range, then split by day, so a backfill over
    months stays cheap and a rerun of any day replaces exactly that day's file.
    """
    df = get_weather_history(start, end)
    if df.empty:
        raise RuntimeError(f"Open-Meteo returned no history for {start}..{end}")
    local_day = df["date"].dt.tz_convert(TZ).dt.date
    uris = []
    for day, day_df in df.groupby(local_day):
        uris.append(write_parquet(day_df, f"raw/weather_history/dt={day:%Y-%m-%d}/weather.parquet",
                                  source="open-meteo-historical-forecast"))
    return uris


def ingest_weather_forecast(weather_forecast: pd.DataFrame,connection):
    weather_forecast = weather_forecast.rename(columns={
            "date": "timestamp",
            "temperature_2m": "temperature_2m_c",
            "wind_speed_10m": "wind_speed_10m_mps",
            "wind_gusts_10m": "wind_gusts_10m_mps",
            "cloud_cover_low": "cloud_cover_low_percent",
            "precipitation": "precipitation_mm",
            "visibility": "visibility_m",
            "wind_speed_850hPa": "wind_speed_850hpa_mps",
            "wind_speed_700hPa": "wind_speed_700hpa_mps",
        })
    if weather_forecast.empty:
            raise RuntimeError("no weather forecast data == we gonna die")

    # Postgres (local dev) keeps Zurich wall-clock time as in the midterm schema
    weather_forecast["timestamp"] = weather_forecast["timestamp"].dt.tz_convert(TZ).dt.tz_localize(None)

    connection.execute(text("DELETE FROM public.weather_forecast"))
    upsert(connection, "weather_forecast", weather_forecast, ("dropzone_id", "timestamp"))
    print(f"Loaded {len(weather_forecast):,} rows into weather_forecast.")

def main():
     """Local development only: load the forecast into Postgres."""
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
                 ingest_weather_forecast(get_weather(), connection)
     finally:
             engine.dispose()

if __name__ == "__main__":
   main()
