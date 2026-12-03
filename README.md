# Illumio API Key Rotation (Terraform)

Rotates the API keys of one or more **service accounts** in the Illumio Console
(`https://<subdomain>.illumio.ai`) via the Public REST API v3 (`/api/public/v3/service_accounts/...`).

The official provider `illumio/illumio-core` has no resource for service accounts or API keys,
so this configuration uses the generic REST provider
[`Mastercard/restapi`](https://registry.terraform.io/providers/Mastercard/restapi) (2.x).

## How it works

- Each service account in `service_accounts` is looked up by name.
- Terraform creates one key it manages per service account (`POST .../service_accounts/{id}/api_keys`).
- `time_rotating` triggers a renewal after `rotation_days` (default 80, configurable per account). The next
  `terraform apply` after that creates the new key **first** and deletes the old one **afterwards**
  (`DELETE .../api_keys?key_ids=...`, `create_before_destroy`).
- If a rotation fails (e.g. 409, network error), the old key stays valid and **the next `apply`
  retries**. The rotation timestamp is stored on the key itself via `force_new` and only takes
  effect after a successful renewal.
- The new keys and their secrets are available as outputs (`keys`, `secrets`).
- Optionally, Terraform also rotates its **own** key (see [Self-rotation](#self-rotation-terraforms-own-key)).

> **Note:** Rotation does not happen by itself. `terraform apply` has to run regularly
> (cron, CI pipeline, ...), at the latest before a key expires (`expires_in_seconds`, default 90 days).

## Requirements

- Terraform >= 1.3
- A **dedicated** service account for Terraform with the **Global Organization Owner** role.
  It talks to the Console API, not the PCE API (`/api/v2/orgs/<org_id>/...`), where service
  accounts are not visible.
- The API allows at most **2 valid keys** per service account. The first `apply` needs a free slot.
  For every **rotation** there must be no other valid key besides the Terraform key, so delete
  manually created keys once the Terraform key is in use.

## Usage

```hcl
# terraform.tfvars (see terraform.tfvars.example)
console_url = "https://<subdomain>.illumio.ai"

service_accounts = {
  "<service-account-1>" = {}                                                     # global defaults
  "<service-account-2>" = { rotation_days = 30 }                                 # rotate more often
  "<service-account-3>" = { expires_in_seconds = 2592000, rotation_days = 25 }   # 30-day keys
}
```

| Setting | Default | Per account |
|---|---|---|
| `expires_in_seconds` | `7776000` (90 days) | yes |
| `rotation_days` | `80` | yes |
| `write_credentials_file` | `false` (global: `write_credential_files`) | yes |

`rotation_days` must be shorter than the key lifetime, and `expires_in_seconds` must not exceed
`max_expiration_in_seconds` from `GET /api/public/v3/settings/api_keys`.

```bash
export TF_VAR_api_username=api_xxxxxxxxxxxxxxxxx   # start credentials, see below
export TF_VAR_api_secret=<secret>

terraform init
terraform apply

terraform output keys                                    # key_id, auth_username, next_rotation per account
terraform output -json secrets | jq -r '.["<name>"]'     # secret of one account
```

Adding an account to `service_accounts` creates a key for it; removing it deletes its Terraform-managed key
(and its credentials file, if enabled).

## Credentials: what goes in, what comes out

### Start credentials (how Terraform authenticates)

Terraform needs an API key of its **own** service account (Global Organization Owner). Create one in the
Illumio Console (*Access → Service Accounts → Add/API key*) and pass it in **one** of these ways:

| Option | How | Note |
|---|---|---|
| Environment variables (recommended) | `export TF_VAR_api_username=api_...` and `export TF_VAR_api_secret=...` | Nothing is written to disk. |
| `terraform.tfvars` | `api_username = "api_..."` and `api_secret = "..."` | File is excluded via `.gitignore`; keep it `chmod 600`. |
| CI/CD secret | Map the secret store entries to `TF_VAR_api_username` / `TF_VAR_api_secret` | |

`api_username` is the key's `auth_username` (`api_` + key id), `api_secret` its secret. Terraform sends
them as HTTP Basic credentials to `https://<subdomain>.illumio.ai/api/public/v3/...`.
Terraform does **not** store the start credentials anywhere.

**Order of precedence:** if a file `credentials_dir/terraform-sa-*.json` exists (created by
[self-rotation](#self-rotation-terraforms-own-key)), Terraform authenticates with the newest one and ignores
`api_username` / `api_secret`. Without self-rotation the start credentials are used on every run and must be
renewed by you before they expire.

### Rotated keys (output)

| What | Where |
|---|---|
| `auth_username`, `key_id`, `next_rotation` per service account | `terraform output keys` |
| Secret per service account | `terraform output -json secrets` |
| Both, as a file per service account (optional) | `.credentials/service-accounts/<name>.json` |
| Terraform's own rotated key (self-rotation) | `.credentials/terraform-sa-<created_at>-<key_id>.json` |
| Everything above, in plain text | `terraform.tfstate` |

With `write_credential_files = true` (or `write_credentials_file = true` per account) Terraform writes

```json
{
  "service_account": "<name>",
  "service_account_id": "<uuid>",
  "key_id": "<key-id>",
  "auth_username": "api_<key-id>",
  "secret": "<secret>",
  "created_at": "2026-01-01T00:00:00.000Z",
  "expires_at": "2026-04-01T00:00:00Z"
}
```

to `credential_files_dir/<name>.json` (default `.credentials/service-accounts`, file mode 0600, directory 0700).
The file is replaced atomically after the new key has been created and **before** the old key is deleted,
so other tools can always read a valid key from it. If a rotation fails, the file keeps the old, still
valid key. Writing the files needs a POSIX shell (macOS, Linux, WSL).

Example for PowerShell:

```powershell
$c    = Get-Content .credentials/service-accounts/<name>.json | ConvertFrom-Json
$cred = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$($c.auth_username):$($c.secret)"))
Invoke-RestMethod -Uri "https://<pce-host>/api/v2/orgs/<org_id>/labels?max_results=1" -Headers @{ Authorization = "Basic $cred" }
```

> The PCE may accept a deleted key for a short while after a rotation until the change has propagated.

Force a rotation of one account right away:

```bash
terraform apply -replace='time_rotating.key["<name>"]'
```

## Self-rotation (Terraform's own key)

Optionally, Terraform also rotates the key of the service account it authenticates with (`self.tf`).

```hcl
# terraform.tfvars
rotate_own_key           = true
own_service_account_name = "<terraform-service-account-name>"
# own_rotation_days      = 80
# credentials_dir        = ".credentials"
```

Do **not** list the own service account in `service_accounts` as well: it would get two managed keys
and every rotation would fail with 409. A precondition stops the plan in that case.

1. **First run (bootstrap):** authenticate with `TF_VAR_api_username` and `TF_VAR_api_secret`. Terraform creates
   its own key and writes it to `credentials_dir/terraform-sa-<created_at>-<key_id>.json`
   (JSON with `auth_username` and `secret`, file mode 0600, directory mode 0700).
2. **Delete the bootstrap key,** e.g. in the Console or with
   `curl -u <new-key>:<secret> -X DELETE "https://<subdomain>.illumio.ai/api/public/v3/service_accounts/<id>/api_keys?key_ids=<bootstrap-key-id>"`.
   Otherwise the service account has 2 keys and rotation fails with 409.
3. **From then on** Terraform automatically authenticates with the **newest** key in `credentials_dir`. The
   file takes precedence over `TF_VAR_api_*`; the variables are no longer needed.

On rotation, Terraform first creates the new own key and writes it to a **new** file. Then the other
keys are rotated. The old file and the old own key are deleted last. If the run aborts at any point,
a valid file is always left behind. This also holds when all keys rotate in the same run.

Force a rotation of the own key right away:

```bash
terraform apply -replace='time_rotating.own_key[0]'
```

> **Caution:** The file in `credentials_dir` is the only way in. If it gets lost (or the key expires
> because no `apply` ran), you have to create a new key for the Terraform service account in the
> Console and bootstrap again with `TF_VAR_api_*`. `.credentials/` is excluded via `.gitignore`.
> In CI pipelines the directory must persist between runs, e.g. in a secret store.

You can test a new key against the PCE:

```bash
NAME="<name>"
U=$(terraform output -json keys    | jq -r --arg n "$NAME" '.[$n].auth_username')
S=$(terraform output -json secrets | jq -r --arg n "$NAME" '.[$n]')
curl -u "$U:$S" "https://<pce-host>/api/v2/orgs/<org_id>/labels?max_results=1"
```

## Important

- **The state contains the secrets in plain text.** Never commit `terraform.tfstate` (see `.gitignore`).
  For long-term use, use an encrypted remote backend.
- Without the state, Terraform no longer knows the keys. In that case delete them by hand in the Console.
- If someone deletes a Terraform-managed key by hand, Terraform does not notice. Single keys cannot be
  read via the API, so the configuration only reads the service account.
  Fix: `terraform apply -replace='time_rotating.key["<name>"]'`.
- `Mastercard/restapi` 3.0.0 failed when reading a key back, so the provider is pinned to `~> 2.0`.

### Upgrading from the single-account version

The variable `service_account_name` was replaced by the map `service_accounts`, and the outputs
`key_id`, `auth_username`, `secret`, `next_rotation` and `service_account_id` by `keys` and `secrets`.
Move the existing state so the current key is kept instead of being rotated:

```bash
terraform state mv 'restapi_object.api_key' 'restapi_object.api_key["<name>"]'
terraform state mv 'time_rotating.key'      'time_rotating.key["<name>"]'
```

## License

[MIT](LICENSE)
