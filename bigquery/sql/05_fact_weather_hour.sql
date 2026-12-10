-- One row = one dropzone x one hour (UTC) of history: the weather of that hour and the
-- label whether at least one valid jump sortie departed in that hour. This is the table
-- the jumpability rule (or a later model) learns from, and the basis for checking it.

CREATE OR REPLACE TABLE `${project}.${curated}.fact_weather_hour`
PARTITION BY DATE(hour_ts)
CLUSTER BY dropzone_id AS
WITH jump_hours AS (
  SELECT dropzone_id, departure_hour_ts AS hour_ts, COUNT(*) AS jump_flights
  FROM `${project}.${curated}.fact_jump_flight`
  WHERE NOT is_duration_outlier
  GROUP BY dropzone_id, departure_hour_ts
)
SELECT
  w.dropzone_id,
  w.hour_ts,                                   -- UTC
  DATETIME(w.hour_ts, 'Europe/Zurich') AS hour_local,
  w.temperature_2m_c,
  w.wind_speed_10m_kmh,
  w.wind_gusts_10m_kmh,
  w.cloud_cover_low_pct,
  w.precipitation_mm,
  w.visibility_m,
  w.wind_speed_850hpa_kmh,
  w.wind_speed_700hpa_kmh,
  COALESCE(j.jump_flights, 0) AS jump_flights,
  j.hour_ts IS NOT NULL       AS jump_happened  -- label
FROM `${project}.${staging}.stg_weather_history` w
LEFT JOIN jump_hours j
  ON j.dropzone_id = w.dropzone_id
 AND j.hour_ts = w.hour_ts;
