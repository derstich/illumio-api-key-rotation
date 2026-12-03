# Rotates the API keys of one or more service accounts in the Illumio Console
# (illumio.ai) via the Public REST API v3 (/api/public/v3/...).
#
# Flow: Terraform creates one key it manages per service account. After `rotation_days`, the next
# `terraform apply` creates a new key first (create_before_destroy) and only then
# deletes the old one. A service account can have at most 2 valid keys, and a
# rotation needs a free slot: besides the Terraform key there must be no other
# valid key.

variable "console_url" {
  description = "URL of the Illumio Console tenant, e.g. https://<subdomain>.illumio.ai"
  type        = string
}

variable "api_username" {
  description = "auth_username of the key Terraform authenticates with (Owner role). Ignored once a credentials file exists in credentials_dir."
  type        = string
  sensitive   = true
  default     = null
}

variable "api_secret" {
  description = "Secret for api_username. Ignored once a credentials file exists in credentials_dir."
  type        = string
  sensitive   = true
  default     = null
}

variable "service_accounts" {
  description = <<-EOT
    Service accounts whose keys are rotated, keyed by service account name.
    Each entry can override expires_in_seconds, rotation_days and
    write_credentials_file; omitted values fall back to the global defaults.
  EOT
  type = map(object({
    expires_in_seconds     = optional(number)
    rotation_days          = optional(number)
    write_credentials_file = optional(bool)
  }))
  default = {}
}

variable "expires_in_seconds" {
  description = "Default lifetime of new keys in seconds (90 days); must not exceed settings/api_keys.max_expiration_in_seconds"
  type        = number
  default     = 7776000
}

variable "rotation_days" {
  description = "Default rotation interval in days: after this many days the next apply creates a new key (must be shorter than the key lifetime)"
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

locals {
  accounts = {
    for name, cfg in var.service_accounts : name => {
      expires_in_seconds = coalesce(cfg.expires_in_seconds, var.expires_in_seconds)
      rotation_days      = coalesce(cfg.rotation_days, var.rotation_days)
      write_file         = cfg.write_credentials_file != null ? cfg.write_credentials_file : var.write_credential_files
    }
  }
}

# Look up each service account by name
data "restapi_object" "service_account" {
  for_each     = local.accounts
  path         = "${local.api}/service_accounts"
  results_key  = "service_accounts"
  search_key   = "name"
  search_value = each.key
  id_attribute = "id"
}

resource "time_rotating" "key" {
  for_each      = local.accounts
  rotation_days = each.value.rotation_days
}

resource "restapi_object" "api_key" {
  for_each     = local.accounts
  path         = "${local.api}/service_accounts/${data.restapi_object.service_account[each.key].id}/api_keys"
  id_attribute = "key_id"

  data = jsonencode({
    service_account_id = data.restapi_object.service_account[each.key].id
    expires_in_seconds = each.value.expires_in_seconds
  })

  # There is no GET endpoint for a single key, and the provider does not substitute
  # "{id}" in read_search, so only the service account is read. A key deleted by hand
  # is therefore not detected; rotation still works.
  read_path = "${local.api}/service_accounts/${data.restapi_object.service_account[each.key].id}"

  destroy_path = "${local.api}/service_accounts/${data.restapi_object.service_account[each.key].id}/api_keys?key_ids={id}"

  # Keys are immutable; don't treat server fields (state, last_login_on, ...) as drift
  ignore_all_server_changes = true

  # With self-rotation this makes the old own key get deleted last, after all other
  # keys have been renewed (see self.tf).
  depends_on = [restapi_object.own_key]

  # Keep the rotation timestamp on the key itself: if a rotation fails, the old value
  # stays in state and the next apply retries (replace_triggered_by would not).
  force_new = [time_rotating.key[each.key].id]

  lifecycle {
    create_before_destroy = true
  }
}

output "keys" {
  description = "Current key per service account (without secret)"
  value = {
    for name, key in restapi_object.api_key : name => {
      service_account_id = data.restapi_object.service_account[name].id
      key_id             = key.id
      auth_username      = jsondecode(key.create_response).auth_username
      next_rotation      = time_rotating.key[name].rotation_rfc3339
    }
  }
}

output "secrets" {
  description = "Current secret per service account, e.g. terraform output -json secrets | jq -r '.[\"<name>\"]'"
  value       = { for name, key in restapi_object.api_key : name => jsondecode(key.create_response).secret }
  sensitive   = true
}
