variable "project_id" {
  type        = string
  description = "GCP-Projekt-ID (not name)"
}

variable "region" {
  type        = string
  default     = "europe-west6"
  description = "Bucket und Datasets"
}

variable "bucket_name" {
  type        = string
  description = "Weltweit eindeutig"
}