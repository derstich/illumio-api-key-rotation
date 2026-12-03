# Rotiert einen API Key eines Service Accounts in der Illumio Console (illumio.ai)
# über die Public REST API v3 (/api/public/v3/...).
#
# Ablauf: Ein von Terraform verwalteter Key wird angelegt. Nach `rotation_days`
# erzeugt das nächste `terraform apply` einen neuen Key (create_before_destroy)
# und löscht erst danach den alten. Pro Service Account sind max. 2 gültige Keys
# erlaubt. Für die Rotation muss ein Platz frei sein: Neben dem Terraform-Key darf
# es also keinen weiteren gültigen Key geben.

variable "console_url" {
  description = "URL des Illumio-Console-Tenants, z. B. https://<subdomain>.illumio.ai"
  type        = string
}

variable "api_username" {
  description = "auth_username des Keys, mit dem Terraform arbeitet (Owner-Rolle). Wird ignoriert, sobald credentials_file existiert."
  type        = string
  sensitive   = true
  default     = null
}

variable "api_secret" {
  description = "Secret zu api_username. Wird ignoriert, sobald credentials_file existiert."
  type        = string
  sensitive   = true
  default     = null
}

variable "service_account_name" {
  description = "Name des Service Accounts, dessen Key rotiert wird"
  type        = string
}

variable "expires_in_seconds" {
  description = "Gültigkeit des neuen Keys in Sekunden (Standard 90 Tage); max. settings/api_keys.max_expiration_in_seconds"
  type        = number
  default     = 7776000
}

variable "rotation_days" {
  description = "Nach so vielen Tagen erzeugt das nächste apply einen neuen Key (muss < Gültigkeit sein)"
  type        = number
  default     = 80
}

provider "restapi" {
  uri                  = var.console_url
  username             = local.api_username
  password             = local.api_secret
  write_returns_object = true
  headers              = { "Content-Type" = "application/json", "Accept" = "application/json" }
}

locals {
  api = "/api/public/v3"
}

# Service Account per Name nachschlagen
data "restapi_object" "service_account" {
  path         = "${local.api}/service_accounts"
  results_key  = "service_accounts"
  search_key   = "name"
  search_value = var.service_account_name
  id_attribute = "id"
}

resource "time_rotating" "key" {
  rotation_days = var.rotation_days
}

resource "restapi_object" "api_key" {
  path         = "${local.api}/service_accounts/${data.restapi_object.service_account.id}/api_keys"
  id_attribute = "key_id"

  data = jsonencode({
    service_account_id = data.restapi_object.service_account.id
    expires_in_seconds = var.expires_in_seconds
  })

  # Einzelne Keys haben keinen GET-Endpunkt. read_search mit "{id}" wird vom
  # Provider nicht ersetzt, daher wird nur der Service Account gelesen (ein manuell
  # gelöschter Key wird dadurch nicht erkannt – die Rotation funktioniert trotzdem).
  read_path = "${local.api}/service_accounts/${data.restapi_object.service_account.id}"

  destroy_path = "${local.api}/service_accounts/${data.restapi_object.service_account.id}/api_keys?key_ids={id}"

  # Keys sind unveränderlich; Serverfelder (state, last_login_on …) nicht als Drift werten
  ignore_all_server_changes = true

  # Bei Selbst-Rotation wird der alte eigene Key so erst ganz zum Schluss gelöscht,
  # nachdem dieser Key bereits erneuert ist (siehe self.tf).
  depends_on = [restapi_object.own_key]

  # Rotationszeitpunkt im Key selbst: Scheitert eine Rotation, bleibt der alte Wert im
  # State und das nächste apply versucht es erneut (replace_triggered_by täte das nicht).
  force_new = [time_rotating.key.id]

  lifecycle {
    create_before_destroy = true
  }
}

output "service_account_id" {
  value = data.restapi_object.service_account.id
}

output "key_id" {
  value = restapi_object.api_key.id
}

output "auth_username" {
  value = jsondecode(restapi_object.api_key.create_response).auth_username
}

output "secret" {
  value     = jsondecode(restapi_object.api_key.create_response).secret
  sensitive = true
}

output "next_rotation" {
  value = time_rotating.key.rotation_rfc3339
}
