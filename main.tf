# Rotates the API key of a service account in the Illumio Console (illumio.ai)
# via the Public REST API v3 (/api/public/v3/...).
#
# Flow: Terraform creates a key it manages. After `rotation_days`, the next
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

variable "service_account_name" {
  description = "Name of the service account whose key is rotated"
  type        = string
}

variable "expires_in_seconds" {
  description = "Lifetime of the new key in seconds (default 90 days); must not exceed settings/api_keys.max_expiration_in_seconds"
  type        = number
  default     = 7776000
}

variable "rotation_days" {
  description = "After this many days the next apply creates a new key (must be shorter than the key lifetime)"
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

# Look up the service account by name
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

  # There is no GET endpoint for a single key, and the provider does not substitute
  # "{id}" in read_search, so only the service account is read. A key deleted by hand
  # is therefore not detected; rotation still works.
  read_path = "${local.api}/service_accounts/${data.restapi_object.service_account.id}"

  destroy_path = "${local.api}/service_accounts/${data.restapi_object.service_account.id}/api_keys?key_ids={id}"

  # Keys are immutable; don't treat server fields (state, last_login_on, ...) as drift
  ignore_all_server_changes = true

  # With self-rotation this makes the old own key get deleted last, after this key
  # has already been renewed (see self.tf).
  depends_on = [restapi_object.own_key]

  # Keep the rotation timestamp on the key itself: if a rotation fails, the old value
  # stays in state and the next apply retries (replace_triggered_by would not).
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
