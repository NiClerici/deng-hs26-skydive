# Instructions: set up, run and verify the pipeline

Run every command from the repo root. Takes about 30 minutes, most of it waiting.

## 0. Prerequisites
- Docker (with Compose), [Terraform](https://developer.hashicorp.com/terraform/install) ≥ 1.5, [gcloud CLI](https://cloud.google.com/sdk/docs/install) (includes `bq`)
- A Google Cloud project with billing enabled. You need the **Owner** role on it, because Terraform creates a service account and IAM bindings. The cost of this pipeline is a few cents.
- Optional: OpenSky API client (`CLIENT_ID` / `CLIENT_SECRET`, free account at opensky-network.org). Without it everything works except loading new flights (see step 4).

```bash
gcloud auth login
gcloud auth application-default login      # credentials for Terraform
gcloud config set project <PROJECT_ID>
```

## 1. Provision the infrastructure (Terraform)
```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars   # set project_id and a globally unique bucket_name
terraform init
terraform plan        # expected: Plan: 11 to add, 0 to change, 0 to destroy.
terraform apply       # confirm with yes
terraform output      # bucket_name, staging_dataset, curated_dataset, pipeline_sa
```
A second `terraform plan` must report `No changes.`. Keep the default region `europe-west6`.

Create the key for the pipeline's service account. It is stored in the git-ignored folder `secrets/`:
```bash
mkdir -p ../secrets
gcloud iam service-accounts keys create ../secrets/pipeline-sa.json \
  --iam-account="$(terraform output -raw pipeline_sa)"
cd ..
```

## 2. Configure
```bash
cp .env.example .env
```
Set `GCP_PROJECT_ID` and `GCS_BUCKET` (= `terraform output -raw bucket_name`). If you have an OpenSky account, also set `CLIENT_ID` and `CLIENT_SECRET`. Leave the rest as it is.

## 3. Start Prefect and load the flight history
```bash
docker compose -f storage/docker-compose.yml up -d --build orchestrator daily_ingestion
docker compose -f storage/docker-compose.yml ps
```
Expected: `orchestrator` is `healthy`, `daily_ingestion` is `Up`. The Prefect UI is at <http://localhost:4200>, and under **Deployments** it shows `daily-ingestion/daily`, `backfill-flights/backfill` and `backfill-weather-history/backfill`.

One-off upload of the Jan–Sep 2026 flights from the committed CSVs (needs no OpenSky):
```bash
docker compose -f storage/docker-compose.yml run --rm daily_ingestion python daily_ingestion/bootstrap_flights_to_gcs.py
```
Expected: one `Wrote … rows to gs://<bucket>/raw/flights/dt=…` line per day, then `Uploaded … flights for … days.`

## 4. Run the daily pipeline once
Prefect UI → **Deployments** → `daily-ingestion/daily` → **Run** → **Quick run**.

Expected: the run is **Completed**. The logs show `Wrote …` for the forecast, flights, weather and reference, then `Running 01_staging_external.sql` … `07_v_forecast_daily.sql`, then 7 lines `OK <check>`.

**Without OpenSky credentials** the task `flights_to_gcs` fails and retries (3 × 15 min). The other three tasks still write to the lake. You can cancel the run once they are Completed and continue with step 5. Step 5 runs the transform and DQ checks.

## 5. Load the weather history
UI: `backfill-weather-history/backfill` → **Run** → **Custom run** with `start` = `2026-01-01` and `end` = yesterday. Or:
```bash
docker compose -f storage/docker-compose.yml exec daily_ingestion \
  prefect deployment run 'backfill-weather-history/backfill' --param start=2026-01-01 --param end=2026-12-09
```
Expected: **Completed** after a few minutes, with one `Wrote … rows` line per day, the 7 SQL files, and 7 × `OK`. Now all curated tables are filled.

## 6. Verify the data lake
```bash
set -a; source .env; set +a
gcloud storage ls gs://$GCS_BUCKET/raw/
gcloud storage ls gs://$GCS_BUCKET/raw/weather_history/ | wc -l
```
Expected: four folders (`flights/`, `reference/`, `weather_forecast/`, `weather_history/`), and one `dt=` folder per loaded day.

## 7. Verify BigQuery
```bash
bq --project_id="$GCP_PROJECT_ID" --location=europe-west6 query --use_legacy_sql=false < bigquery/verify.sql
```
Expected ([`bigquery/verify.sql`](../bigquery/verify.sql)):
- all `duplicates` rows are 0
- `dim_dropzone` 6
- `fact_forecast_jumpability` about 1,008 (6 dropzones × 168 h)
- `jumpability_range` `n_jump_hours` about 1,200
- `fact_weather_hour` = 6 × 24 × the number of weather days

The data product:
```bash
bq --project_id="$GCP_PROJECT_ID" --location=europe-west6 query --use_legacy_sql=false \
  'SELECT * FROM skydive_curated.v_forecast_daily WHERE dropzone_id = "LSGB" ORDER BY day_local'
```
Expected: one row per day of the next 7 days. `jumpable_hours` is between 0 and 24; in winter it is often 0 (see [Known limitations](../README.md#known-limitations)).

## 8. Rerun (idempotency)
Run `daily-ingestion/daily` again and repeat step 7. The counts are the same: the same lake files are overwritten, and every table is rebuilt.

## 9. Backfill flights (needs OpenSky)
```bash
docker compose -f storage/docker-compose.yml exec daily_ingestion \
  prefect deployment run 'backfill-flights/backfill' --param start=2026-10-01 --param end=2026-10-02
```
Expected: one `flights_to_gcs` task per day, then transform and DQ. Keep ranges short because of the OpenSky quota. If the quota is hit, the task log shows the retry and the day is **not** written.

## 10. Data-quality failure (optional)
In `daily_ingestion/dq_checks.py`, change `wind_speed_10m_kmh < 0` to `< 100`. Then rebuild (`docker compose -f storage/docker-compose.yml up -d --build daily_ingestion`) and run step 5 for a single day. Expected: the run is **Failed** with `FAIL wind_not_negative` and `RuntimeError: DQ checks failed`. Revert the change and rebuild.

## 11. Tear down
```bash
docker compose -f storage/docker-compose.yml down -v
cd terraform && terraform destroy && cd ..
rm -rf secrets/
```

## Troubleshooting
| Symptom | Cause / fix |
|---|---|
| `Environment variable GCP_PROJECT_ID is not set` | `.env` missing or not filled in (step 2) |
| `File /secrets/pipeline-sa.json was not found` | key not created in `secrets/` (step 1) |
| `403 … Permission denied` on GCS or BigQuery | wrong project in `.env`, or the key belongs to another project's service account |
| `gcloud iam service-accounts keys create` refused | your organisation blocks key creation (`iam.disableServiceAccountKeyCreation`); use a personal project |
| Terraform: `Cloud Resource Manager API has not been used` | `gcloud services enable cloudresourcemanager.googleapis.com`, then `terraform apply` again |
| `Cannot query hive partitioned data … without any associated files` | a lake folder is still empty: do steps 3 and 4 before step 5 |
| Flights task fails with 401 / `OpenSky request failed` | wrong or missing OpenSky credentials, or quota reached (HTTP 429, resets after up to 24 h) |
| Deployments missing in the UI | `docker compose -f storage/docker-compose.yml logs daily_ingestion` |
| Code change has no effect | the code is copied into the image: `up -d --build daily_ingestion` |

---

## Appendix: local PostgreSQL (midterm, development only)
The production pipeline above does not use Postgres. The local midterm stack still works for development. It needs the `POSTGRES_*` and `PGADMIN_*` values from `.env.example`.
```bash
docker compose -f storage/docker-compose.yml up -d postgres pgadmin          # pgAdmin: http://localhost:5050
R="docker compose -f storage/docker-compose.yml run --rm ingestion python"
$R storage/scripts/manual_data_ingest.py            # dropzones + jump aircraft
$R storage/scripts/weather_history_data_ingest.py   # history from data/past
$R storage/scripts/flight_history_data_ingest.py    # history from data/flights
$R daily_ingestion/forecast_ingestion_weather.py    # 7-day forecast
cat storage/sql/get_jumpability_range.sql | docker compose -f storage/docker-compose.yml exec -T postgres psql -U skydive -d skydive
cat storage/sql/get_jumpable_time.sql     | docker compose -f storage/docker-compose.yml exec -T postgres psql -U skydive -d skydive
```
Check: `docker compose -f storage/docker-compose.yml exec postgres psql -U skydive -d skydive -c "SELECT dropzone_id, count(*) FILTER (WHERE jumpable) FROM jumpable_time GROUP BY 1;"`. Note: the Postgres wind columns are named `*_mps`, but the values are km/h (fixed in BigQuery).
