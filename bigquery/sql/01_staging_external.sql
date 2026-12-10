-- Raw layer as BigQuery external tables: the Parquet files stay in the GCS data lake and
-- BigQuery reads them at query time (no copy). The hive folders (dt=..., run_date=...)
-- become a DATE column, and new folders are picked up automatically on the next query.

-- One row = one departure as received from OpenSky.
CREATE OR REPLACE EXTERNAL TABLE `${project}.${staging}.ext_flights`
WITH PARTITION COLUMNS (dt DATE)
OPTIONS (
  format = 'PARQUET',
  uris = ['gs://${bucket}/raw/flights/*'],
  hive_partition_uri_prefix = 'gs://${bucket}/raw/flights'
);

-- One row = one dropzone x one hour of archived weather, as received from Open-Meteo.
CREATE OR REPLACE EXTERNAL TABLE `${project}.${staging}.ext_weather_history`
WITH PARTITION COLUMNS (dt DATE)
OPTIONS (
  format = 'PARQUET',
  uris = ['gs://${bucket}/raw/weather_history/*'],
  hive_partition_uri_prefix = 'gs://${bucket}/raw/weather_history'
);

-- One row = one dropzone x one forecast hour x one forecast run (run_date).
CREATE OR REPLACE EXTERNAL TABLE `${project}.${staging}.ext_weather_forecast`
WITH PARTITION COLUMNS (run_date DATE)
OPTIONS (
  format = 'PARQUET',
  uris = ['gs://${bucket}/raw/weather_forecast/*'],
  hive_partition_uri_prefix = 'gs://${bucket}/raw/weather_forecast'
);

-- Reference data: a single file each, so no partition columns.
CREATE OR REPLACE EXTERNAL TABLE `${project}.${staging}.ext_dropzones`
OPTIONS (
  format = 'PARQUET',
  uris = ['gs://${bucket}/raw/reference/dropzones.parquet']
);

CREATE OR REPLACE EXTERNAL TABLE `${project}.${staging}.ext_jump_aircraft`
OPTIONS (
  format = 'PARQUET',
  uris = ['gs://${bucket}/raw/reference/jump_aircraft.parquet']
);
