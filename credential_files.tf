# Optional: write the current key of each service account to a JSON file, e.g.
# .credentials/service-accounts/<name>.json, so other tools can pick up the new
# secret after every rotation.
#
# The file is written atomically (temp file + rename) after the new key has been
# created and before the old key is deleted. If a rotation fails, the file keeps
# the old, still valid key. Requires a POSIX shell (/bin/sh): macOS, Linux or WSL.

variable "write_credential_files" {
  description = "Default for writing a credentials file per service account (can be overridden per account)"
  type        = bool
  default     = false
}

variable "credential_files_dir" {
  description = "Directory for the per-account credentials files (created with mode 0700, files 0600)"
  type        = string
  default     = ".credentials/service-accounts"
}

locals {
  account_credential_files = {
    for name, acc in local.accounts : name => {
      file = "${var.credential_files_dir}/${replace(name, "/[^A-Za-z0-9._-]/", "_")}.json"
    } if acc.write_file
  }
}

resource "terraform_data" "credentials_file" {
  for_each = local.account_credential_files

  # A new key (rotation) writes a new file
  triggers_replace = restapi_object.api_key[each.key].id

  input = {
    file   = each.value.file
    key_id = restapi_object.api_key[each.key].id
  }

  provisioner "local-exec" {
    interpreter = ["/bin/sh", "-c"]
    command     = <<-EOT
      set -eu
      umask 077
      dir=$(dirname "$FILE")
      mkdir -p "$dir"
      chmod 700 "$dir"
      tmp="$FILE.tmp.$$"
      printf '%s\n' "$CONTENT" > "$tmp"
      mv -f "$tmp" "$FILE"
    EOT
    environment = {
      FILE = each.value.file
      CONTENT = jsonencode({
        service_account    = each.key
        service_account_id = data.restapi_object.service_account[each.key].id
        key_id             = restapi_object.api_key[each.key].id
        auth_username      = jsondecode(restapi_object.api_key[each.key].create_response).auth_username
        secret             = jsondecode(restapi_object.api_key[each.key].create_response).secret
        created_at         = jsondecode(restapi_object.api_key[each.key].create_response).created_at
        expires_at         = timeadd(jsondecode(restapi_object.api_key[each.key].create_response).created_at, "${local.accounts[each.key].expires_in_seconds}s")
      })
    }
  }

  # Remove the file only if it still holds this (old) key. On rotation the new file
  # is written first (create_before_destroy) and must not be deleted here.
  provisioner "local-exec" {
    when        = destroy
    interpreter = ["/bin/sh", "-c"]
    command     = <<-EOT
      if [ -f "$FILE" ] && grep -q "\"key_id\":\"$KEY_ID\"" "$FILE"; then rm -f "$FILE"; fi
    EOT
    environment = {
      FILE   = self.input.file
      KEY_ID = self.input.key_id
    }
  }

  lifecycle {
    create_before_destroy = true
  }
}

output "credential_files" {
  description = "Credentials file per service account (only accounts with write_credentials_file enabled)"
  value       = { for name, f in local.account_credential_files : name => f.file }
}
