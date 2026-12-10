# Backlog

Owner in brackets, see [division of responsibilities](architecture.md#division-of-responsibilities). Both = done together.

**Pitch (W3)**
- [x] README, data sources, use case, Architecture v0.1 (Both)
- [x] Division of responsibilities (Both)
- [x] Verify dropzone coordinates (Jan)
- [X] Identify jump aircraft for LSZL, LSZO, LSZG, LSZK (Nico)

**Midterm (W7, submitted Thu 22.10.2026 15:30)**
- [x] Ingestion scripts: weather, forecast (Jan), flights (Nico)
- [x] Seed list of jump aircraft, `data/jump_aircraft.csv` (Nico)
- [x] Weather backfill script, Historical Forecast API (Jan)
- [x] Postgres schema + Docker Compose (Nico)
- [x] Prefect flows with schedule, backfill and retries (replaces Airflow) (Jan)
- [x] First transformation: join weather and flights (Both)
- [x] Architecture v0.2, setup and verification steps (Both)

**Final (W14, submit by Thu 10.12.2026 20:00)**
- [x] Terraform: GCS bucket, BigQuery datasets, service account + IAM (Nico)
- [x] Ingestion to GCS, one Parquet file per day / run (Jan, Nico)
- [x] Transformation to BigQuery: staging + curated (Both)
- [x] Table grain, partitioning, clustering (Both)
- [x] ~~Prediction model~~ replaced by the P5–P95 rule, see [architecture](architecture.md#evolution) (Both)
- [x] Data-quality checks as a flow task (Jan, Nico)
- [x] Final architecture, evolution, README, runbook, limitations (Both)
- [ ] Reload flights after the OpenSky quota incident (2026-11-08..12-05, 01-02, 01-03, 01-24) (Nico)

**Ideas after the final**
- Daylight check (Open-Meteo `is_day`)
- One range per dropzone; classifier on `fact_weather_hour`
- Remote Terraform state in GCS; incremental `MERGE` instead of full recompute
