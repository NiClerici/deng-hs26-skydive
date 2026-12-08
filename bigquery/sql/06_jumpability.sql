-- Translated from storage/sql/get_jumpability_range.sql (jump_hours + final SELECT)
-- and storage/sql/get_jumpable_time.sql.

-- One row = the whole history: the weather limits under which jump sorties took place
-- (5th / 95th percentile of the jump hours, so one flight in a storm does not widen the
-- range until nothing is ruled out). Column names min_ / max_ kept from the midterm.
CREATE OR REPLACE TABLE `${project}.${curated}.jumpability_range` AS
WITH jump_hours AS (
  -- every flight hour counts once, so busy hours do not weigh more than others.
  -- Midterm: date_trunc('hour', (ts AT TIME ZONE 'UTC') AT TIME ZONE 'Europe/Zurich'),
  -- because flights were UTC and weather was Zurich time. Now both are UTC: plain join.
  SELECT DISTINCT dropzone_id, departure_hour_ts AS hour_ts
  FROM `${project}.${curated}.fact_jump_flight`
  WHERE NOT is_duration_outlier
),
jump_weather AS (
  SELECT w.*
  FROM jump_hours h
  JOIN `${project}.${staging}.stg_weather_history` w
    ON w.dropzone_id = h.dropzone_id
   AND w.hour_ts = h.hour_ts
)
-- Postgres: percentile_cont(p) WITHIN GROUP (ORDER BY x) as an aggregate.
-- BigQuery: PERCENTILE_CONT(x, p) OVER () as a window function -> DISTINCT gives one row.
SELECT DISTINCT
  PERCENTILE_CONT(temperature_2m_c,      0.05) OVER () AS min_temp,
  PERCENTILE_CONT(temperature_2m_c,      0.95) OVER () AS max_temp,
  PERCENTILE_CONT(wind_speed_10m_kmh,    0.05) OVER () AS min_wind,
  PERCENTILE_CONT(wind_speed_10m_kmh,    0.95) OVER () AS max_wind,
  PERCENTILE_CONT(wind_gusts_10m_kmh,    0.95) OVER () AS max_gust,
  PERCENTILE_CONT(cloud_cover_low_pct,   0.05) OVER () AS min_cloud_low,
  PERCENTILE_CONT(cloud_cover_low_pct,   0.95) OVER () AS max_cloud_low,
  PERCENTILE_CONT(precipitation_mm,      0.95) OVER () AS max_precip,
  PERCENTILE_CONT(visibility_m,          0.05) OVER () AS min_visibility,
  PERCENTILE_CONT(visibility_m,          0.95) OVER () AS max_visibility,
  PERCENTILE_CONT(wind_speed_850hpa_kmh, 0.05) OVER () AS min_wind_850,
  PERCENTILE_CONT(wind_speed_850hpa_kmh, 0.95) OVER () AS max_wind_850,
  PERCENTILE_CONT(wind_speed_700hpa_kmh, 0.05) OVER () AS min_wind_700,
  PERCENTILE_CONT(wind_speed_700hpa_kmh, 0.95) OVER () AS max_wind_700,
  COUNT(*) OVER ()                                      AS n_jump_hours  -- how much evidence the range rests on
FROM jump_weather;


-- One row = one dropzone x one forecast hour (UTC) of the latest forecast run.
-- Per-variable flags and jumpable = all flags true. Only the bad direction excludes an
-- hour (wind, gusts, low cloud, rain, wind aloft above the limit; visibility below it);
-- temperature is checked on both sides.
-- Midterm: weather_forecast only held the latest run (delete + insert); the lake keeps
-- every run, so the latest one is selected with MAX(run_date).
CREATE OR REPLACE TABLE `${project}.${curated}.fact_forecast_jumpability`
PARTITION BY DATE(hour_ts)
CLUSTER BY dropzone_id AS
SELECT
  f.dropzone_id,
  f.hour_ts,                                          -- UTC
  DATETIME(f.hour_ts, 'Europe/Zurich')  AS hour_local,
  f.run_date,
  f.temperature_2m_c,
  f.wind_speed_10m_kmh,
  f.wind_gusts_10m_kmh,
  f.cloud_cover_low_pct,
  f.precipitation_mm,
  f.visibility_m,
  f.wind_speed_850hpa_kmh,
  f.wind_speed_700hpa_kmh,
  (f.temperature_2m_c       BETWEEN r.min_temp AND r.max_temp) AS temp_ok,
  (f.wind_speed_10m_kmh     <= r.max_wind)                     AS wind_ok,
  (f.wind_gusts_10m_kmh     <= r.max_gust)                     AS gust_ok,
  (f.cloud_cover_low_pct    <= r.max_cloud_low)                AS cloud_ok,
  (f.precipitation_mm       <= r.max_precip)                   AS precip_ok,
  (f.visibility_m           >= r.min_visibility)               AS visibility_ok,
  (f.wind_speed_850hpa_kmh  <= r.max_wind_850)                 AS wind_850_ok,
  (f.wind_speed_700hpa_kmh  <= r.max_wind_700)                 AS wind_700_ok,
  (
        f.temperature_2m_c      BETWEEN r.min_temp AND r.max_temp
    AND f.wind_speed_10m_kmh    <= r.max_wind
    AND f.wind_gusts_10m_kmh    <= r.max_gust
    AND f.cloud_cover_low_pct   <= r.max_cloud_low
    AND f.precipitation_mm      <= r.max_precip
    AND f.visibility_m          >= r.min_visibility
    AND f.wind_speed_850hpa_kmh <= r.max_wind_850
    AND f.wind_speed_700hpa_kmh <= r.max_wind_700
  ) AS jumpable
FROM `${project}.${staging}.stg_weather_forecast` f
CROSS JOIN `${project}.${curated}.jumpability_range` r   -- exactly one row
WHERE f.run_date = (SELECT MAX(run_date) FROM `${project}.${staging}.stg_weather_forecast`);
