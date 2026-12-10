-- Staging (silver): typed, renamed and deduplicated copies of the raw data.
-- If the same record arrived twice (e.g. a rerun), the row ingested last wins
-- (QUALIFY ROW_NUMBER() ... ORDER BY _ingested_at DESC = 1).
-- Full recompute on every run: the data is small, and a rebuild is idempotent.
-- Note: Open-Meteo returns wind speeds in km/h (no wind_speed_unit is requested);
-- the midterm Postgres columns were wrongly named *_mps.

-- One row = one departure (dropzone, departure time UTC, aircraft).
CREATE OR REPLACE TABLE `${project}.${staging}.stg_flights`
PARTITION BY dt
CLUSTER BY dropzone_id AS
SELECT
  dropzone_id,
  `date`                AS departure_ts,       -- UTC
  LOWER(icao24)         AS icao24,
  NULLIF(callsign, '')  AS callsign,
  DepartureAirport      AS departure_airport,
  ArrivalAirport        AS arrival_airport,
  Duration              AS duration_s,
  dt,                                          -- Zurich calendar day of the departure
  _source,
  _ingested_at
FROM `${project}.${staging}.ext_flights`
WHERE dropzone_id IS NOT NULL AND `date` IS NOT NULL
QUALIFY ROW_NUMBER() OVER (
  PARTITION BY dropzone_id, `date`, LOWER(icao24)
  ORDER BY _ingested_at DESC
) = 1;

-- One row = one dropzone x one hour (UTC) of archived weather.
CREATE OR REPLACE TABLE `${project}.${staging}.stg_weather_history`
PARTITION BY dt
CLUSTER BY dropzone_id AS
SELECT
  dropzone_id,
  `date`             AS hour_ts,               -- UTC, start of the hour
  temperature_2m     AS temperature_2m_c,
  wind_speed_10m     AS wind_speed_10m_kmh,
  wind_gusts_10m     AS wind_gusts_10m_kmh,
  cloud_cover_low    AS cloud_cover_low_pct,
  precipitation      AS precipitation_mm,
  visibility         AS visibility_m,
  wind_speed_850hPa  AS wind_speed_850hpa_kmh,
  wind_speed_700hPa  AS wind_speed_700hpa_kmh,
  dt,
  _ingested_at
FROM `${project}.${staging}.ext_weather_history`
WHERE dropzone_id IS NOT NULL AND `date` IS NOT NULL
QUALIFY ROW_NUMBER() OVER (
  PARTITION BY dropzone_id, `date`
  ORDER BY _ingested_at DESC
) = 1;

-- One row = one dropzone x one forecast hour (UTC) x one forecast run. All runs are kept.
CREATE OR REPLACE TABLE `${project}.${staging}.stg_weather_forecast`
PARTITION BY run_date
CLUSTER BY dropzone_id AS
SELECT
  dropzone_id,
  `date`             AS hour_ts,
  temperature_2m     AS temperature_2m_c,
  wind_speed_10m     AS wind_speed_10m_kmh,
  wind_gusts_10m     AS wind_gusts_10m_kmh,
  cloud_cover_low    AS cloud_cover_low_pct,
  precipitation      AS precipitation_mm,
  visibility         AS visibility_m,
  wind_speed_850hPa  AS wind_speed_850hpa_kmh,
  wind_speed_700hPa  AS wind_speed_700hpa_kmh,
  run_date,
  _ingested_at
FROM `${project}.${staging}.ext_weather_forecast`
WHERE dropzone_id IS NOT NULL AND `date` IS NOT NULL
QUALIFY ROW_NUMBER() OVER (
  PARTITION BY run_date, dropzone_id, `date`
  ORDER BY _ingested_at DESC
) = 1;
