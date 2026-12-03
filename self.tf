# Self-rotation: Terraform also rotates the key of the service account it
# authenticates with.
#
# Flow:
#   1. First run: authenticate with the bootstrap key from TF_VAR_api_username and
#      TF_VAR_api_secret. Terraform creates its own key and writes it to a file in
#      credentials_dir (mode 0600).
#   2. Then delete the bootstrap key. Otherwise the limit of 2 keys is reached and
#      rotation fails with 409.
#   3. Every later run authenticates with the newest key in credentials_dir. On
#      rotation the new key is created first and written to a NEW file. The old
#      file and the old key are deleted only afterwards. If any step fails, a valid
#      file is always left behind.
#
# File name: terraform-sa-<created_at>-<key_id>.json. The timestamp sorts
# lexicographically, so the newest key always wins.

variable "rotate_own_key" {
  description = "Also rotate the key of Terraform's own service account"
  type        = bool
  default     = false
}

variable "own_service_account_name" {
  description = "Name of the service account Terraform authenticates with (only used when rotate_own_key = true)"
  type        = string
  default     = null

  validation {
    condition     = !var.rotate_own_key || var.own_service_account_name != null
    error_message = "own_service_account_name must be set when rotate_own_key = true."
  }
}

variable "own_rotation_days" {
  description = "Rotation interval for the own key in days (must be shorter than the key lifetime)"
  type        = number
  default     = 80
}

variable "credentials_dir" {
  description = "Directory holding the current own key (terraform-sa-*.json). If a file exists there, it takes precedence over api_username and api_secret."
  type        = string
  default     = ".credentials"
}

locals {
  credential_files = sort(fileset(var.credentials_dir, "terraform-sa-*.json"))
  file_credentials = length(local.credential_files) > 0 ? jsondecode(file("${var.credentials_dir}/${local.credential_files[length(local.credential_files) - 1]}")) : null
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

  # Keep the rotation timestamp on the key itself: if a rotation fails, the old value
  # stays in state and the next apply retries (replace_triggered_by would not).
  force_new = [time_rotating.own_key[0].id]

  lifecycle {
    create_before_destroy = true

    precondition {
      condition     = !contains(keys(var.service_accounts), var.own_service_account_name)
      error_message = "own_service_account_name must not also be listed in service_accounts: it would get two managed keys and every rotation would fail with 409."
    }
  }
}

locals {
  own_key = var.rotate_own_key ? jsondecode(restapi_object.own_key[0].create_response) : null
}

resource "local_sensitive_file" "own_credentials" {
  count                = var.rotate_own_key ? 1 : 0
  filename             = "${var.credentials_dir}/terraform-sa-${replace(replace(replace(local.own_key.created_at, "-", ""), ":", ""), ".", "")}-${restapi_object.own_key[0].id}.json"
  file_permission      = "0600"
  directory_permission = "0700"
  content = jsonencode({
    key_id        = restapi_object.own_key[0].id
    auth_username = local.own_key.auth_username
    secret        = local.own_key.secret
    created_at    = local.own_key.created_at
  })

  # Write the new file first, delete the old one afterwards
  lifecycle {
    create_before_destroy = true
  }
}

output "own_key_id" {
  value = var.rotate_own_key ? restapi_object.own_key[0].id : null
}

output "own_next_rotation" {
  value = var.rotate_own_key ? time_rotating.own_key[0].rotation_rfc3339 : null
}
