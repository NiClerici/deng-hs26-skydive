#werte für .env der pipeline
output "bucket_name" { value = google_storage_bucket.lake.name }
output "staging_dataset" { value = google_bigquery_dataset.staging.dataset_id }
output "curated_dataset" { value = google_bigquery_dataset.curated.dataset_id }
output "pipeline_sa" { value = google_service_account.pipeline.email }