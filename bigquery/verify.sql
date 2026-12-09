-- Verification after a pipeline run (not part of the pipeline). One result table.
-- Run from the repo root, see docs/instruction.md step 7:
--   bq --project_id="$GCP_PROJECT_ID" --location=europe-west6 query --use_legacy_sql=false < bigquery/verify.sql
-- Expected: every row with check_type = 'duplicates' has value 0; row counts as in the comments.

SELECT 'rows' AS check_type, 'dim_dropzone' AS object, COUNT(*) AS value          -- 6
FROM skydive_curated.dim_dropzone
UNION ALL
SELECT 'rows', 'dim_jump_aircraft', COUNT(*) FROM skydive_curated.dim_jump_aircraft
UNION ALL
SELECT 'rows', 'fact_jump_flight', COUNT(*) FROM skydive_curated.fact_jump_flight  -- > 0
UNION ALL
SELECT 'rows', 'fact_weather_hour', COUNT(*) FROM skydive_curated.fact_weather_hour  -- 6 x 24 x loaded days
UNION ALL
SELECT 'rows', 'fact_forecast_jumpability', COUNT(*)                                 -- ~1,008 (6 x 168)
FROM skydive_curated.fact_forecast_jumpability
UNION ALL
SELECT 'n_jump_hours', 'jumpability_range', MAX(n_jump_hours)                        -- ~1,200
FROM skydive_curated.jumpability_range
UNION ALL
SELECT 'days', 'stg_flights (distinct dt)', COUNT(DISTINCT dt) FROM skydive_staging.stg_flights
UNION ALL
SELECT 'days', 'stg_weather_history (distinct dt)', COUNT(DISTINCT dt) FROM skydive_staging.stg_weather_history
UNION ALL
SELECT 'duplicates', 'fact_weather_hour grain', COUNT(*) - COUNT(DISTINCT FORMAT('%s|%t', dropzone_id, hour_ts))
FROM skydive_curated.fact_weather_hour
UNION ALL
SELECT 'duplicates', 'fact_forecast_jumpability grain', COUNT(*) - COUNT(DISTINCT FORMAT('%s|%t', dropzone_id, hour_ts))
FROM skydive_curated.fact_forecast_jumpability
UNION ALL
SELECT 'duplicates', 'stg_flights grain', COUNT(*) - COUNT(DISTINCT FORMAT('%s|%t|%s', dropzone_id, departure_ts, icao24))
FROM skydive_staging.stg_flights
ORDER BY check_type, object;
