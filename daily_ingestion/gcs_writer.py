"""Write DataFrames as Parquet straight from memory into the GCS data lake.

Production path: API -> DataFrame (RAM) -> gs://<bucket>/raw/... ; nothing is stored locally.
Credentials come from GOOGLE_APPLICATION_CREDENTIALS (service-account key), never from code.
"""
import io
import os
from functools import lru_cache

import pandas as pd
from google.cloud import storage


def _env(name: str) -> str:
    value = os.environ.get(name)
    if not value:
        raise RuntimeError(f"Environment variable {name} is not set (see .env.example)")
    return value


@lru_cache(maxsize=1)
def _bucket() -> storage.Bucket:
    """One client per process, created on first use."""
    client = storage.Client(project=_env("GCP_PROJECT_ID"))
    return client.bucket(_env("GCS_BUCKET"))


def write_parquet(df: pd.DataFrame, path: str, source: str) -> str:
    """Write df as Parquet to gs://<bucket>/<path>.

    The path is deterministic per day / run, so a rerun replaces the file instead of
    adding a second one: the load is idempotent.
    """
    df = df.copy()
    df["_source"] = source                           # lineage: where from
    df["_ingested_at"] = pd.Timestamp.now(tz="UTC")  # lineage: when

    # pandas picks s/ms/us/ns depending on the source; one unit (microseconds = BigQuery's
    # TIMESTAMP precision) keeps the schema identical across all files of a table
    for col in df.select_dtypes(include=["datetimetz", "datetime"]).columns:
        df[col] = df[col].astype("datetime64[us, UTC]")

    buffer = io.BytesIO()                            # in memory, not on disk
    df.to_parquet(buffer, index=False)

    blob = _bucket().blob(path)
    blob.upload_from_string(buffer.getvalue(), content_type="application/vnd.apache.parquet")
    uri = f"gs://{blob.bucket.name}/{path}"
    print(f"Wrote {len(df):,} rows to {uri}")
    return uri
