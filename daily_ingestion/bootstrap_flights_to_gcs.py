"""One-off migration: flight history CSVs (data/flights/, Jan-Sep 2026) -> raw/flights/dt=.../

Not part of the production path. OpenSky's quota does not allow re-fetching a whole year
quickly, so the history collected for the midterm is uploaded once. New days are loaded by
the Prefect flow (daily / backfill-flights), which writes the same paths and schema.

Run from the repo root:  uv run --env-file .env python daily_ingestion/bootstrap_flights_to_gcs.py
"""
from pathlib import Path

import pandas as pd

from daily_ingestion_flight import FLIGHT_SCHEMA
from gcs_writer import write_parquet

FLIGHTS_DIR = Path(__file__).resolve().parent.parent / "data" / "flights"
TZ = "Europe/Zurich"


def load_csvs() -> pd.DataFrame:
    frames = []
    for csv in sorted(FLIGHTS_DIR.glob("flight_*.csv")):
        df = pd.read_csv(csv)
        df["dropzone_id"] = csv.name.split("_")[1]               # flight_LSGB_... -> LSGB
        df["date"] = pd.to_datetime(df["date"], utc=True)       # CSV times are UTC (script/flight_data.py)
        frames.append(df)
    flights = pd.concat(frames, ignore_index=True).astype(FLIGHT_SCHEMA)
    # the CSVs were written in append mode, so repeated runs can have left duplicates
    return flights.drop_duplicates(subset=["dropzone_id", "date", "icao24"])


def main():
    flights = load_csvs()
    # One file per Zurich day with ALL dropzones of that day; otherwise one dropzone
    # would overwrite another's file. Same dt convention as the daily flow.
    local_day = flights["date"].dt.tz_convert(TZ).dt.date
    for day, day_df in flights.groupby(local_day):
        write_parquet(day_df, f"raw/flights/dt={day:%Y-%m-%d}/flights.parquet", source="opensky_bootstrap_csv")
    print(f"Uploaded {len(flights):,} flights for {local_day.nunique()} days.")


if __name__ == "__main__":
    main()
