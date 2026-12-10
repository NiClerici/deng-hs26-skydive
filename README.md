# Skydive Jumpability Pipeline

End-to-end batch pipeline on Google Cloud: it learns from past jump flights under which weather skydiving happened, and marks every hour of the 7-day forecast as **jumpable or not** for 6 Swiss dropzones.

**Setup and run: [docs/instruction.md](docs/instruction.md)** · Architecture: [docs/architecture.md](docs/architecture.md) · Backlog: [docs/backlog.md](docs/backlog.md)

## Use case
- **User:** skydivers and dropzone operators.
- **Question:** Is the weather in the next 7 days good enough to jump at my dropzone, and in which hours?
- **Data product:** `skydive_curated.v_forecast_daily` (per dropzone and day: number of jumpable hours, first and last jumpable hour), with `fact_forecast_jumpability` holding the per-hour detail.
- **Method (rule, not a model):** we take the hours in which jump aircraft actually flew, look up the weather of those hours, and use the 5th–95th percentile of each weather variable as the limits. A forecast hour is `jumpable` if every variable is inside its limit.

## Data sources
| | Flights | Historical weather | Weather forecast |
|---|---|---|---|
| Provider | [OpenSky Network](https://openskynetwork.github.io/opensky-api/) `/flights/departure` | [Open-Meteo Historical Forecast API](https://open-meteo.com/en/docs/historical-forecast-api) | [Open-Meteo Forecast API](https://open-meteo.com/en/docs) |
| Purpose | Proxy for jump operations (label) | Weather at the time of the flights | Input for the next 7 days |
| Access | REST/JSON, OAuth2 client credentials (`CLIENT_ID` / `CLIENT_SECRET`), quota + rate limit | REST/JSON, no key | REST/JSON, no key |
| Schema | per departure: `icao24`, `callsign`, first/last seen (epoch), departure/arrival airport | hourly: timestamp + 8 floats (temperature 2 m, wind 10 m, gusts, low cloud, precipitation, visibility, wind 850 / 700 hPa) | same as history |
| Update | daily (yesterday) | daily (yesterday) | daily, 7 days ahead |
| Volume | ≈ 17k departures for 2026, ≈ 50–150 per day | 6 dropzones × 24 h per day (≈ 50k rows for 2026) | 6 × 168 = 1,008 rows per run |

Reference data (maintained by hand in the repo): [`data/swiss_dropzones.csv`](data/swiss_dropzones.csv) (6 dropzones, coordinates) and [`data/jump_aircraft.csv`](data/jump_aircraft.csv) (known jump aircraft per dropzone).

**Data-quality risks:** a departure is only a proxy for a jump; OpenSky returns every aircraft (flight schools, private), so only known jump aircraft are kept; receiver coverage in Alpine valleys has gaps; weather is model output, not measurement; OpenSky rate limits can drop whole days; UTC vs. local time when joining weather and flights.

## Architecture
```
OpenSky / Open-Meteo / repo CSVs
   │  Prefect (Docker Compose): daily 04:00 UTC + backfill flows, retries
   ▼
GCS data lake  gs://<bucket>/raw/<source>/dt=YYYY-MM-DD/*.parquet      (raw)
   │  BigQuery external tables (read the Parquet in place)
   ▼
BigQuery skydive_staging   stg_*  typed + deduplicated                  (silver)
   ▼
BigQuery skydive_curated   dims, facts, jumpability rule, serving view  (gold)
   ▼
DQ checks (flow fails on any violation)
```
Bucket, datasets, service account and IAM are created with Terraform ([`terraform/`](terraform)). Diagram, evolution from v0.1 and responsibilities: [docs/architecture.md](docs/architecture.md).

## Ingestion
Production path: API → pandas DataFrame in memory → Parquet → GCS ([`daily_ingestion/gcs_writer.py`](daily_ingestion/gcs_writer.py)). Nothing is written to local disk. Each file gets `_source` and `_ingested_at` for lineage.

| Source | Lake path | Load type | Why |
|---|---|---|---|
| Flights | `raw/flights/dt=YYYY-MM-DD/flights.parquet` | incremental, one file per Zurich day | history does not change; OpenSky quota makes full reloads impossible |
| Weather history | `raw/weather_history/dt=YYYY-MM-DD/weather.parquet` | incremental, one file per day | same; one API call per dropzone covers any date range |
| Forecast | `raw/weather_forecast/run_date=YYYY-MM-DD/forecast.parquet` | full snapshot per run, old runs kept | a forecast is replaced as a whole; old runs allow checking forecast quality later |
| Reference | `raw/reference/{dropzones,jump_aircraft}.parquet` | full refresh every run | tiny files |

- **Idempotent:** the path is fixed per day / run, so a rerun or backfill overwrites the same file instead of adding a second one.
- **Failure behaviour:** API tasks retry 3× (Open-Meteo after 5 min, OpenSky after 15 min because of the rate limit). If OpenSky fails, the task raises instead of writing an empty file, so a missing day is visible (see [Known limitations](#known-limitations)).
- **One-off bootstrap:** Jan–Sep 2026 flights were collected for the midterm as CSV ([`data/flights/`](data/flights)) and are uploaded once with [`bootstrap_flights_to_gcs.py`](daily_ingestion/bootstrap_flights_to_gcs.py), because re-fetching them would take days of OpenSky quota.

## Data lake (Cloud Storage)
The bucket is created by [`terraform/main.tf`](terraform/main.tf). Storage class, encryption, versioning and soft delete are Google's defaults.

| Setting | Value | Why |
|---|---|---|
| Location | `europe-west6` (Zurich), single region | same region as the BigQuery datasets |
| Storage class | Standard | every run reads the files |
| Access | uniform (IAM only), public access prevented | no per-file permissions to manage |
| Pipeline access | service account with `storage.objectAdmin` on this bucket only | least privilege |
| Encryption | Google-managed keys | no sensitive data |
| Versioning | off | reruns overwrite files on purpose |
| Soft delete | 7 days | an overwritten or deleted file can still be restored |
| Lifecycle rules | none | all raw data is kept |

Size of our lake on 2026-12-10: 686 objects, about 6.8 MiB, on average 10 KiB per file.

**Restore a file** within the 7 days: list its earlier versions, then restore one by its generation number.
```bash
gcloud storage ls --soft-deleted gs://<bucket>/<path>
gcloud storage restore gs://<bucket>/<path>#<generation>
```

**Careful:** `terraform destroy` deletes the bucket **including all data** (`force_destroy = true`).

## Data model (BigQuery)
All SQL is in [`bigquery/sql/`](bigquery/sql) and runs in file order. All timestamps are UTC; `*_local` columns are Europe/Zurich for reading.

| Table | Type | One row = | Partition | Cluster | Used for |
|---|---|---|---|---|---|
| `skydive_staging.ext_*` | external | one row of a raw Parquet file | hive `dt` / `run_date` | – | reading the lake without copying |
| `stg_flights` | staging | one departure (dropzone, time, aircraft) | `dt` | `dropzone_id` | cleaned input for facts |
| `stg_weather_history` | staging | dropzone × hour | `dt` | `dropzone_id` | |
| `stg_weather_forecast` | staging | dropzone × forecast hour × forecast run | `run_date` | `dropzone_id` | |
| `dim_dropzone` | dimension | one dropzone | – | – | names, coordinates |
| `dim_jump_aircraft` | dimension | one jump aircraft of a dropzone | – | – | filter for jump flights |
| `fact_jump_flight` | fact | one sortie of a known jump aircraft that landed where it took off | `DATE(departure_ts)` | `dropzone_id` | flights per day / dropzone, outlier flag |
| `fact_weather_hour` | fact | dropzone × hour of history, with label `jump_happened` | `DATE(hour_ts)` | `dropzone_id` | deriving the limits; training table for a later ML model |
| `jumpability_range` | aggregate | one row for the whole history (P5 / P95 limits) | – | – | the rule |
| `fact_forecast_jumpability` | fact | dropzone × hour of the latest forecast, with one flag per variable and `jumpable` | `DATE(hour_ts)` | `dropzone_id` | hourly detail for the user |
| `v_forecast_daily` | view | dropzone × local day | – | – | **data product** |

Facts join to `dim_dropzone` on `dropzone_id`; `fact_jump_flight` joins to `dim_jump_aircraft` on (`icao24`, `dropzone_id`).

**Partitioning and clustering:** the typical query is "the next days for dropzone X" or "flights of dropzone X in month Y". Partitioning by date lets BigQuery read only those days, and clustering by `dropzone_id` only that dropzone's blocks. Dimensions and the one-row aggregate are too small to partition. Honest trade-off: at today's size (tens of thousands of rows) the saving is small; the layout is chosen for the query pattern and for growth.

## Transformations and why
| Step | Reason |
|---|---|
| External tables on the lake, then `stg_*` | ELT: raw data stays untouched in GCS; all logic is SQL in the warehouse and can be rerun anytime |
| Dedup with `QUALIFY ROW_NUMBER() … ORDER BY _ingested_at DESC = 1` | if a record arrives twice (rerun, overlapping backfill), the newest wins |
| Only known jump aircraft that land where they took off | OpenSky returns every departure; landing elsewhere is a transfer flight, not a jump sortie |
| Duration outliers (outside Q1 − 1.5 IQR / Q3 + 1.5 IQR, per dropzone) are **flagged** (`is_duration_outlier`), not deleted | removes sightseeing / cross-country flights from the rule, but keeps them visible; per dropzone because sortie lengths differ (Bex ≈ 29 min, Reichenbach ≈ 16 min) |
| Each jump hour counts once | busy hours must not weigh more than others |
| Limits = 5th / 95th percentile, not min / max | one flight in a storm would otherwise allow almost everything |
| Only the bad direction excludes an hour (more wind, more cloud, less visibility); temperature both sides | calm air or good visibility is never a reason not to jump |
| Full recompute (`CREATE OR REPLACE`) every run | the data is small, so a rebuild costs almost nothing and is idempotent by design; `MERGE` would be the next step at larger volume |

## Orchestration, reliability and data quality
[Prefect](https://docs.prefect.io) runs in Docker Compose ([`daily_ingestion/flow.py`](daily_ingestion/flow.py)). We chose it over Airflow because it is plain Python and needs one container; Airflow would need its own image, metadata DB and DAG setup.

| Deployment | Trigger | Steps |
|---|---|---|
| `daily-ingestion/daily` | cron `0 4 * * *` (UTC) | forecast, flights of yesterday, weather of yesterday, reference (in parallel) → `transform_bigquery` → `data_quality_checks` |
| `backfill-flights/backfill` | manual, `start` / `end` | flights per day → transform → DQ |
| `backfill-weather-history/backfill` | manual, `start` / `end` | weather history → transform → DQ |

- **Rerun:** a rerun of `daily` loads the same day again (overwrite), and the transform rebuilds every table, so counts stay the same.
- **Backfill ≠ retry:** retries repeat a failed task for temporary errors (network, rate limit). Backfills load past days on purpose. Transform and DQ have **no retries**: an SQL or data error does not fix itself.
- **Data-quality checks** ([`daily_ingestion/dq_checks.py`](daily_ingestion/dq_checks.py)) run after every transform. Each one counts bad rows, and the flow fails if any count is > 0: unique grain of `fact_weather_hour` and `fact_forecast_jumpability`, no NULL keys, wind ≥ 0, flight duration > 0, every forecast dropzone exists in `dim_dropzone`, the forecast reaches at least 5 days ahead.

## Security
- No credentials in the repo: `.env`, `terraform.tfvars`, `secrets/` and the Terraform state are git-ignored; [`.env.example`](.env.example) and [`terraform.tfvars.example`](terraform/terraform.tfvars.example) are the templates.
- The pipeline runs as its own service account with least privilege: `storage.objectAdmin` on the lake bucket only, `bigquery.dataEditor` on the two datasets only, `bigquery.jobUser` on the project (queries are project-level jobs).
- The bucket blocks public access. The service-account key is created with `gcloud`, not Terraform, so it never ends up in the state file. In Docker it is mounted read-only, not built into the image.

## Known limitations
- **Rule, not a model:** one P5–P95 range for all dropzones. `fact_weather_hour` (label `jump_happened`) is ready as a training table for a later classifier.
- **Winter:** the limits come mostly from summer flights, so in winter almost no hour is jumpable. There is also no daylight check yet.
- **Mainly Bex and Reichenbach:** the other dropzones have few or no known jump aircraft yet.
- **Flight gaps:** 2026-01-02, 01-03, 11-29 to 12-05 and 12-08 are not loaded yet because the OpenSky daily quota was reached. The backfill flow loads them later without code changes.
- **Simple setup:** Terraform state is local, the pipeline uses a service-account key file, and Prefect runs on a laptop (scheduled runs only happen while it is on).
- **Full recompute:** all tables are rebuilt on every run. That is fine at this size; `MERGE` would be the next step for larger data.
- **Many small files:** the lake gains a few small files per day, which will slow down BigQuery reads as they pile up.

## Repository layout
```
daily_ingestion/   Prefect flows, ingestion, GCS writer, BigQuery runner, DQ checks
bigquery/sql/      staging + curated SQL (run in file order)
terraform/         GCS bucket, BigQuery datasets, service account, IAM
storage/           Dockerfile, docker-compose.yml; Postgres schema + scripts (local dev, midterm);
                   storage/sql/get_callsigns.sql + get_jump_aircraft_duration_range.sql: analysis used to find the jump aircraft
data/              reference CSVs, midterm history CSVs
script/            one-off API scripts that built data/flights and data/past (run with uv run)
docs/              runbook, architecture, backlog
```

## Team
- Nico Clerici
- Jan Walker
