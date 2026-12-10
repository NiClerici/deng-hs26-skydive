-- Serving view for the end user. One row = one dropzone x one day (Europe/Zurich) of the
-- latest forecast: how many hours are jumpable, and when the first and last one is.
-- A view (not a table): it is always computed from fact_forecast_jumpability, so it can
-- never be out of date with it.

CREATE OR REPLACE VIEW `${project}.${curated}.v_forecast_daily` AS
SELECT
  f.dropzone_id,
  d.name                                            AS dropzone_name,
  DATE(f.hour_local)                                AS day_local,
  COUNT(*)                                          AS forecast_hours,
  COUNTIF(f.jumpable)                               AS jumpable_hours,
  ROUND(SAFE_DIVIDE(COUNTIF(f.jumpable), COUNT(*)), 2) AS jumpable_share,
  MIN(IF(f.jumpable, TIME(f.hour_local), NULL))     AS first_jumpable_hour,
  MAX(IF(f.jumpable, TIME(f.hour_local), NULL))     AS last_jumpable_hour
FROM `${project}.${curated}.fact_forecast_jumpability` f
JOIN `${project}.${curated}.dim_dropzone` d USING (dropzone_id)
GROUP BY f.dropzone_id, d.name, DATE(f.hour_local);
