#run bigquery tarnformation

import os
from pathlib import Path
from string import Template

from google.cloud import bigquery

SQL_DIR = Path(__file__).resolve().parent.parent / "bigquery" / "sql"

def sql_params()-> dict:
    #Values replace ${} in files
    return {
        "project": os.environ["GCP_PROJECT_ID"],
        "bucket": os.environ["GCS_BUCKET"],
        "staging":os.environ.get("BQ_STAGING_DATASET","skydive_staging"),
        "curated": os.environ.get("BQ_CURATED_DATASET","skydive_curated"),
    }

def render(sql_file: Path, params: dict) -> str:
    #read .sql file and replace ${} with values from params
    raw_sql = sql_file.read_text()
    return Template(raw_sql).substitute(params)

def run() -> None:
    #run all .sql files in order
    params = sql_params()
    client = bigquery.Client(project=params["project"],
                             location="europe-west6")
    sql_files = sorted(SQL_DIR.glob("*.sql")) # 01, 02 etc.
    if not sql_files:
        raise RuntimeError(f"No .sql files found in {SQL_DIR}")

    for sql_file in sql_files:
        print (f"Running {sql_file.name}...")
        sql = render(sql_file, params)
        job = client.query(sql)
        job.result()  # wait until biqquery job is done
        print(f"  done, {job.total_bytes_processed or 0:,} bytes processed")

if __name__ == "__main__":
    run()