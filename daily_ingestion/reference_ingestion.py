"""Seed / reference data from the repo -> raw/reference/ in the data lake.

swiss_dropzones.csv and jump_aircraft.csv are maintained by hand in the repo (not fetched
from an API). They are tiny, so every run does a full refresh: the files are replaced.
"""
from pathlib import Path

import pandas as pd

from gcs_writer import write_parquet

DATA_DIR = Path(__file__).resolve().parent.parent / "data"


def to_gcs():
    dropzones = pd.read_csv(DATA_DIR / "swiss_dropzones.csv").astype(
        {"dz_id": "string", "name": "string", "lat": "float64", "lon": "float64", "elevation_m": "Int64"})
    aircraft = pd.read_csv(DATA_DIR / "jump_aircraft.csv", dtype="string")
    return [
        write_parquet(dropzones, "raw/reference/dropzones.parquet", source="repo:data/swiss_dropzones.csv"),
        write_parquet(aircraft, "raw/reference/jump_aircraft.parquet", source="repo:data/jump_aircraft.csv"),
    ]


if __name__ == "__main__":
    to_gcs()
