terraform {
  required_version = ">= 1.5"

  required_providers {
    google = {
      source  = "hashicorp/google" # Provider = Plugin, das Terraform-Code in Google-API-Aufrufe übersetzt
      version = "~> 7.0"           # erlaubt 7.x, aber nicht 8.0 → reproduzierbar
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}