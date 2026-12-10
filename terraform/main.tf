# API
resource "google_project_service" "apis" {
  for_each = toset([
    "storage.googleapis.com",
    "bigquery.googleapis.com",
    "iam.googleapis.com",
  ])
  service            = each.value
  disable_on_destroy = false
}

#DataLake
resource "google_storage_bucket" "lake" {
  name                        = var.bucket_name
  location                    = var.region
  uniform_bucket_level_access = true #rights only over iam
  public_access_prevention    = "enforced"
  force_destroy               = true

  depends_on = [google_project_service.apis]
}

#Warehouse
resource "google_bigquery_dataset" "staging" { #silver
  dataset_id                 = "skydive_staging"
  location                   = var.region
  delete_contents_on_destroy = true
  depends_on                 = [google_project_service.apis]
}

resource "google_bigquery_dataset" "curated" { #gold
  dataset_id                 = "skydive_curated"
  location                   = var.region
  delete_contents_on_destroy = true
  depends_on                 = [google_project_service.apis]
}

#pipeline
resource "google_service_account" "pipeline" {
  account_id   = "skydive-pipeline"
  display_name = "Skydive Prefect pipeline"
  depends_on   = [google_project_service.apis]
}

#iam least priviliged
resource "google_storage_bucket_iam_member" "pipeline_lake" {
  bucket = google_storage_bucket.lake.name #only this bucket
  role   = "roles/storage.objectAdmin"     #read write
  member = "serviceAccount:${google_service_account.pipeline.email}"
}

resource "google_bigquery_dataset_iam_member" "pipeline_staging" {
  dataset_id = google_bigquery_dataset.staging.dataset_id # nur DIESES Dataset
  role       = "roles/bigquery.dataEditor"                # Tabellen anlegen/füllen
  member     = "serviceAccount:${google_service_account.pipeline.email}"
}

resource "google_bigquery_dataset_iam_member" "pipeline_curated" {
  dataset_id = google_bigquery_dataset.curated.dataset_id # nur DIESES Dataset
  role       = "roles/bigquery.dataEditor"                # Tabellen anlegen/füllen
  member     = "serviceAccount:${google_service_account.pipeline.email}"
}

resource "google_project_iam_member" "pipeline_jobs" {
  project = var.project_id
  role    = "roles/bigquery.jobUser" # Queries laufen als "Job" im PROJEKT, nicht im Dataset
  member  = "serviceAccount:${google_service_account.pipeline.email}"
}