-- Dimensions (gold). Small reference tables: no partitioning (it would only add overhead),
-- a full rebuild every run.

-- One row = one Swiss dropzone (airfield).
CREATE OR REPLACE TABLE `${project}.${curated}.dim_dropzone` AS
SELECT
  dz_id        AS dropzone_id,   -- ICAO code of the airfield, e.g. LSGB
  name,
  lat,
  lon,
  elevation_m
FROM `${project}.${staging}.ext_dropzones`;

-- One row = one known jump aircraft (transponder code) of a dropzone.
CREATE OR REPLACE TABLE `${project}.${curated}.dim_jump_aircraft` AS
SELECT DISTINCT
  LOWER(icao24) AS icao24,       -- hex transponder code, e.g. 4b4488
  dz_id         AS dropzone_id,
  registration                   -- e.g. HBZYU
FROM `${project}.${staging}.ext_jump_aircraft`;
