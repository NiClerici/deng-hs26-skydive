from string import Template

from google.cloud import bigquery, storage
from bigquery_transform import sql_params

CHECKS = {
    "grain_fact_weather_hour": """
        SELECT COUNT(*) FROM (
          SELECT dropzone_id, hour_ts
          FROM `${project}.${curated}.fact_weather_hour`
          GROUP BY 1, 2 HAVING COUNT(*) > 1
        )
    """,
     "no_null_keys_weather": """
        SELECT COUNT(*) FROM `${project}.${curated}.fact_weather_hour`
        WHERE dropzone_id IS NULL OR hour_ts IS NULL
    """,
    "wind_not_negative": """
        SELECT COUNT(*) FROM `${project}.${curated}.fact_weather_hour`
        WHERE wind_speed_10m_kmh < 0
    """,
    "jump_duration_positive": """
        SELECT COUNT(*) FROM `${project}.${curated}.fact_jump_flight`
        WHERE duration_s <= 0
    """,
    "forecast_dropzone_in_dim": """
        SELECT COUNT(*)
        FROM `${project}.${curated}.fact_forecast_jumpability` f
        LEFT JOIN `${project}.${curated}.dim_dropzone` d
          ON f.dropzone_id = d.dropzone_id
        WHERE d.dropzone_id IS NULL
    """,
    "grain_forecast": """
        SELECT COUNT(*) FROM (
          SELECT dropzone_id, hour_ts
          FROM `${project}.${curated}.fact_forecast_jumpability`
          GROUP BY 1, 2 HAVING COUNT(*) > 1
        )
    """,
    "forecast_reaches_5_days": """
        SELECT COUNT(*) FROM (
          SELECT MAX(hour_ts) AS last_hour
          FROM `${project}.${curated}.fact_forecast_jumpability`
          HAVING MAX(hour_ts) < TIMESTAMP_ADD(CURRENT_TIMESTAMP(), INTERVAL 5 DAY)
        )
    """,
}

def run(day = None):
    params = sql_params()
    client = bigquery.Client(project=params["project"], location="europe-west6")
    failures = []

    for name, sql in CHECKS.items():
        query = Template(sql).substitute(params)
        bad_rows = list(client.query(query).result())[0][0]

        if bad_rows == 0:
            print(f"OK {name}")
        else:
            print(f"FAIL {name}: {bad_rows:,} bad rows")
            failures.append(name)

    if failures:
        raise RuntimeError(f"DQ checks failed {failures}")


if __name__ == "__main__":
    run()
