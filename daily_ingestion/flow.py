"""Prefect flows: APIs -> GCS data lake (raw/). Transformation and DQ checks follow in later steps."""
from datetime import date, timedelta
from zoneinfo import ZoneInfo

from prefect import flow, task, serve
from prefect.runtime import flow_run

import daily_ingestion_flight as flights
import forecast_ingestion_weather as weather
import reference_ingestion as reference
import bigquery_transform
import dq_checks

TZ = ZoneInfo("Europe/Zurich")


# Retries only on the API tasks: they fail for temporary reasons (network, rate limit).
@task(retries=3, retry_delay_seconds=300)
def forecast_to_gcs(run_date: date):
    return weather.to_gcs(run_date)

@task(retries=3, retry_delay_seconds=900)  # OpenSky rate limit -> wait longer
def flights_to_gcs(day: date):
    return flights.to_gcs(day)

@task(retries=3, retry_delay_seconds=300)
def weather_history_to_gcs(start: date, end: date):
    return weather.history_to_gcs(start, end)

@task
def reference_to_gcs():
    return reference.to_gcs()

@task
def transform_bigquery():
    bigquery_transform.run()

@task
def data_quality_checks(day = None):
    dq_checks.run(day)


@flow(log_prints=True)
def daily_ingestion(day: date | None = None):
    """Loads `day` (default: yesterday, Zurich) and today's 7-day forecast into the lake."""
    if day is None:
        day = flow_run.scheduled_start_time.astimezone(TZ).date() - timedelta(days=1)
    run_date = day + timedelta(days=1)

    # The sources are independent, so they run in parallel
    futures = [
        forecast_to_gcs.submit(run_date),
        flights_to_gcs.submit(day),
        weather_history_to_gcs.submit(day, day),
        reference_to_gcs.submit(),
    ]
    for future in futures:
        future.result()  # wait; raises if a task failed after all its retries

    transform_bigquery()  # runs after all sources are in the lake, but not in parallel
    data_quality_checks(day)  # runs after the transform, but not in parallel


@flow(log_prints=True)
def backfill_flights(start: date, end: date):
    """Re-loads the flights of every day in start..end (one task per day)."""
    day = start
    while day <= end:
        flights_to_gcs(day)
        day += timedelta(days=1)
    transform_bigquery()  
    data_quality_checks()  # runs after the transform, but not in parallel


@flow(log_prints=True)
def backfill_weather_history(start: date, end: date):
    """Loads the weather history start..end (one API call per dropzone, one file per day)."""
    weather_history_to_gcs(start, end)
    transform_bigquery() 
    data_quality_checks()  # runs after the transform, but not in parallel


if __name__ == "__main__":
    serve(
        daily_ingestion.to_deployment(name="daily", cron="0 4 * * *"),
        backfill_flights.to_deployment(name="backfill"),
        backfill_weather_history.to_deployment(name="backfill"),
    )
