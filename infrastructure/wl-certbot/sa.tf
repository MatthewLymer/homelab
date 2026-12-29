resource "google_service_account" "default" {
  account_id   = local.serviceAccount
  display_name = local.serviceAccount
}

resource "google_dns_managed_zone_iam_member" "default_lymer_ca" {
  managed_zone = data.google_dns_managed_zone.lymer_ca.name
  role         = "roles/editor"
  member       = "serviceAccount:${google_service_account.default.email}"
}

resource "google_project_iam_member" "default_dns_reader" {
  project = local.project.id
  role    = "roles/dns.reader"
  member  = "serviceAccount:${google_service_account.default.email}"
}

resource "google_secret_manager_secret" "default_sa_key" {
  secret_id = "${local.serviceAccount}_sa_key"

  replication {
    auto {}
  }
}
