# Selbst-Rotation: Terraform tauscht auch den Key des Service Accounts, mit dem es
# sich selbst anmeldet.
#
# Ablauf:
#   1. Erster Lauf: Anmeldung mit dem Bootstrap-Key aus TF_VAR_api_username und
#      TF_VAR_api_secret. Terraform legt einen eigenen Key an und schreibt ihn nach
#      credentials_file (Rechte 0600).
#   2. Danach den Bootstrap-Key löschen. Sonst ist das Limit von 2 Keys erreicht
#      und die Rotation scheitert mit 409.
#   3. Jeder weitere Lauf meldet sich mit dem Key aus credentials_file an. Bei
#      einer Rotation wird erst der neue Key angelegt und in die Datei geschrieben,
#      der alte wird als Letztes gelöscht.

variable "rotate_own_key" {
  description = "Auch den Key des eigenen (Terraform-)Service-Accounts rotieren"
  type        = bool
  default     = false
}

variable "own_service_account_name" {
  description = "Name des Service Accounts, mit dem Terraform sich anmeldet (nur bei rotate_own_key = true)"
  type        = string
  default     = null

  validation {
    condition     = !var.rotate_own_key || var.own_service_account_name != null
    error_message = "Bei rotate_own_key = true muss own_service_account_name gesetzt sein."
  }
}

variable "own_rotation_days" {
  description = "Rotationsintervall für den eigenen Key in Tagen (muss kleiner als die Gültigkeit sein)"
  type        = number
  default     = 80
}

variable "credentials_file" {
  description = "Datei mit dem aktuellen eigenen Key (auth_username und secret). Wenn sie existiert, hat sie Vorrang vor api_username und api_secret."
  type        = string
  default     = ".credentials/terraform-sa.json"
}

locals {
  file_credentials = fileexists(var.credentials_file) ? jsondecode(file(var.credentials_file)) : null
  api_username     = local.file_credentials != null ? local.file_credentials.auth_username : var.api_username
  api_secret       = local.file_credentials != null ? local.file_credentials.secret : var.api_secret
}

data "restapi_object" "own_service_account" {
  count        = var.rotate_own_key ? 1 : 0
  path         = "${local.api}/service_accounts"
  results_key  = "service_accounts"
  search_key   = "name"
  search_value = var.own_service_account_name
  id_attribute = "id"
}

resource "time_rotating" "own_key" {
  count         = var.rotate_own_key ? 1 : 0
  rotation_days = var.own_rotation_days
}

resource "restapi_object" "own_key" {
  count        = var.rotate_own_key ? 1 : 0
  path         = "${local.api}/service_accounts/${data.restapi_object.own_service_account[0].id}/api_keys"
  id_attribute = "key_id"

  data = jsonencode({
    service_account_id = data.restapi_object.own_service_account[0].id
    expires_in_seconds = var.expires_in_seconds
  })

  read_path    = "${local.api}/service_accounts/${data.restapi_object.own_service_account[0].id}"
  destroy_path = "${local.api}/service_accounts/${data.restapi_object.own_service_account[0].id}/api_keys?key_ids={id}"

  ignore_all_server_changes = true

  lifecycle {
    create_before_destroy = true
    replace_triggered_by  = [time_rotating.own_key[count.index]]
  }
}

resource "local_sensitive_file" "own_credentials" {
  count           = var.rotate_own_key ? 1 : 0
  filename        = var.credentials_file
  file_permission = "0600"
  content = jsonencode({
    key_id        = restapi_object.own_key[0].id
    auth_username = jsondecode(restapi_object.own_key[0].create_response).auth_username
    secret        = jsondecode(restapi_object.own_key[0].create_response).secret
  })
}

output "own_key_id" {
  value = var.rotate_own_key ? restapi_object.own_key[0].id : null
}

output "own_next_rotation" {
  value = var.rotate_own_key ? time_rotating.own_key[0].rotation_rfc3339 : null
}
