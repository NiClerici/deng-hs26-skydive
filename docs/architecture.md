# Architecture (final)

```mermaid
flowchart LR
    subgraph Sources
        OS[OpenSky flights]
        HW[Open-Meteo history]
        FC[Open-Meteo forecast]
        SEED[repo CSVs: dropzones, jump aircraft]
    end

    subgraph Docker Compose
        PF[Prefect server + worker<br/>daily 04:00 UTC, backfills, retries]
    end

    subgraph GCP [Google Cloud, provisioned by Terraform]
        GCS[(GCS data lake<br/>raw/source/dt=…/*.parquet)]
        EXT[BigQuery external tables]
        STG[(skydive_staging<br/>stg_* typed, deduplicated)]
        CUR[(skydive_curated<br/>dims, facts, jumpability_range,<br/>fact_forecast_jumpability)]
        V[v_forecast_daily]
    end

    OS & HW & FC & SEED --> PF
    PF -- Parquet from memory --> GCS
    GCS --> EXT --> STG --> CUR --> V
    PF -. transform_bigquery .-> STG
    PF -. data_quality_checks .-> CUR
    V --> USER[Skydivers / dropzone operators]
    TF[Terraform] -. bucket, datasets,<br/>service account, IAM .-> GCP
```

| Lifecycle stage | Implementation |
|---|---|
| Generation | OpenSky (flights), Open-Meteo (history, forecast), hand-maintained CSVs |
| Ingestion | Prefect tasks in Python; API → DataFrame → Parquet → GCS, one file per day / run |
| Storage | GCS = raw lake (cheap, keeps everything); BigQuery = warehouse |
| Transformation | SQL in BigQuery: external → staging (silver) → curated (gold), full recompute |
| Serving | `v_forecast_daily`, `fact_forecast_jumpability` |
| Undercurrents | **Orchestration:** Prefect schedule, retries, backfills. **DataOps:** DQ task fails the flow, lineage columns. **Security:** least-privilege service account, no secrets in git. **IaC:** Terraform |

## Evolution

**v0.1 (pitch, week 3)**
```mermaid
flowchart LR
    SRC[Open-Meteo + OpenSky] --> ING[Python ingestion] --> RAW[(Postgres, later GCS)]
    RAW --> TRF[SQL transformation] --> CUR[(Postgres, later BigQuery)] --> MOD[Prediction]
    AF[Airflow] -.-> ING
    TF[Terraform] -.-> CLOUD[GCS + BigQuery]
```
**v0.2 (midterm, week 7):** the same flow, running locally: Prefect instead of Airflow, Postgres tables, transformation as two SQL views.

**Final (week 13):** as shown above.

| Change | From → to | Why |
|---|---|---|
| Orchestrator | Airflow → Prefect (v0.2) | plain Python and one container; Airflow needs its own image, metadata DB and DAGs for two small jobs |
| Storage | Postgres → GCS lake + BigQuery | course requirement; object storage is cheap for raw files, BigQuery for analysis; storage and compute are separate |
| Load pattern | upsert into Postgres → overwrite one Parquet file per day / run | the same idempotency without a database; the lake keeps every forecast run |
| Transformation | views in Postgres, run by hand → SQL files run by the flow | the curated tables are always rebuilt after new data, and the DQ checks can run right after |
| Prediction | classifier → rule (P5–P95 of the weather in jump hours) | too little reliable labelled data (2 of 6 dropzones), and a rule is explainable. `fact_weather_hour` is kept as the training table for a later model |
| Outliers | deleted in the view → flagged (`is_duration_outlier`) | "do not silently delete invalid data" |
| Time zones | weather in Zurich time, flights in UTC → everything UTC | the midterm join had to convert time zones; now a plain join |
| Units | wind columns named `*_mps` → `*_kmh` | Open-Meteo returns km/h; the midterm names were wrong |
| OpenSky errors | an error became an empty day (task green) → the task fails and retries | found during the December backfill: "a green task is not enough" |
| Data quality | none → DQ task after every transform | wrong data must stop the flow, not reach the user |

## Division of responsibilities
Each of us owns one data source end to end and one platform part. The data model, the prediction and the docs are shared. Every pull request is reviewed by the other person, so both of us can explain the whole pipeline.

| Area | Nico Clerici | Jan Walker |
|---|---|---|
| Data source | Flights (OpenSky): ingestion, rate limits, identifying jump aircraft, "jump happened" label | Weather (Open-Meteo): history + forecast ingestion, variable choice, time zones |
| Platform, midterm | PostgreSQL schema, Docker Compose | Prefect flows: schedule, retries, backfill |
| Platform, final | Terraform (GCS, BigQuery, IAM), BigQuery transformation | Cloud ingestion to GCS, data-quality checks |
| Shared | data model (grain, partitioning), jumpability rule, README, architecture | <- same |
