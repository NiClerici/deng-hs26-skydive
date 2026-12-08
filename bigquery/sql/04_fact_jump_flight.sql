-- Translated from storage/sql/get_jumpability_range.sql (CTEs jump_flights + duration_fences).
--
-- One row = one departure of a known jump aircraft of that dropzone that landed where it
-- took off (a jump sortie candidate).
-- Change vs. the midterm view: flights outside the duration fences are no longer dropped
-- here but flagged (is_duration_outlier), so the filter stays visible and explainable;
-- 06_jumpability.sql applies it.

CREATE OR REPLACE TABLE `${project}.${curated}.fact_jump_flight`
PARTITION BY DATE(departure_ts)
CLUSTER BY dropzone_id AS
WITH jump_flights AS (
  -- only known jump aircraft of that dropzone, and only flights that land where they took off
  -- (landing elsewhere = repositioning flight, not a jump sortie)
  SELECT f.*
  FROM `${project}.${staging}.stg_flights` f
  WHERE f.departure_airport = f.arrival_airport
    AND EXISTS (
      SELECT 1 FROM `${project}.${curated}.dim_jump_aircraft` j
      WHERE LOWER(j.icao24) = LOWER(f.icao24) AND j.dropzone_id = f.dropzone_id
    )
),
duration_fences AS (
  -- IQR fences per dropzone (Q1 - 1.5 IQR, Q3 + 1.5 IQR): a sortie at Bex (~29 min)
  -- is not comparable with one at Reichenbach (~16 min).
  -- Postgres: percentile_cont(0.25) WITHIN GROUP (ORDER BY duration) ... GROUP BY dropzone_id
  -- BigQuery: PERCENTILE_CONT is a window function -> OVER (PARTITION BY ...) + DISTINCT
  SELECT
    dropzone_id,
    q1 - 1.5 * (q3 - q1) AS lower_bound,
    q3 + 1.5 * (q3 - q1) AS upper_bound
  FROM (
    SELECT DISTINCT
      dropzone_id,
      PERCENTILE_CONT(duration_s, 0.25) OVER (PARTITION BY dropzone_id) AS q1,
      PERCENTILE_CONT(duration_s, 0.75) OVER (PARTITION BY dropzone_id) AS q3
    FROM jump_flights
  )
)
SELECT
  f.dropzone_id,
  LOWER(f.icao24)                          AS icao24,
  f.departure_ts,                          -- UTC
  TIMESTAMP_TRUNC(f.departure_ts, HOUR)    AS departure_hour_ts,  -- Postgres: date_trunc('hour', ...)
  DATETIME(f.departure_ts, 'Europe/Zurich') AS departure_local,   -- for reading only
  f.duration_s,
  f.duration_s NOT BETWEEN d.lower_bound AND d.upper_bound AS is_duration_outlier
FROM jump_flights f
JOIN duration_fences d USING (dropzone_id);
