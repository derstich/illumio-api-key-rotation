# Illumio API Key Rotation (Terraform)

Rotates the API key of a **service account** in the Illumio Console (`https://<subdomain>.illumio.ai`)
via the Public REST API v3 (`/api/public/v3/service_accounts/...`).

The official provider `illumio/illumio-core` has no resource for service accounts or API keys,
so this configuration uses the generic REST provider
[`Mastercard/restapi`](https://registry.terraform.io/providers/Mastercard/restapi) (2.x).

## How it works

- The service account is looked up by name.
- Terraform creates a key it manages (`POST .../service_accounts/{id}/api_keys`).
- `time_rotating` triggers a renewal after `rotation_days` (default 80). The next `terraform apply`
  after that creates the new key **first** and deletes the old one **afterwards**
  (`DELETE .../api_keys?key_ids=...`, `create_before_destroy`).
- If a rotation fails (e.g. 409, network error), the old key stays valid and **the next `apply`
  retries**. The rotation timestamp is stored on the key itself via `force_new` and only takes
  effect after a successful renewal.
- The new key and its secret are available as outputs.
- Optionally, Terraform also rotates its **own** key (see [Self-rotation](#self-rotation-terraforms-own-key)).

> **Note:** Rotation does not happen by itself. `terraform apply` has to run regularly
> (cron, CI pipeline, ...), at the latest before the key expires (`expires_in_seconds`, default 90 days).

## Requirements

- Terraform >= 1.3
- A **dedicated** service account for Terraform with the **Global Organization Owner** role.
  It talks to the Console API, not the PCE API (`/api/v2/orgs/<org_id>/...`), where service
  accounts are not visible.
- The API allows at most **2 valid keys** per service account. The first `apply` needs a free slot.
  For every **rotation** there must be no other valid key besides the Terraform key, so delete
  manually created keys once the Terraform key is in use.

## Usage

```bash
cp terraform.tfvars.example terraform.tfvars   # set console_url and service_account_name

export TF_VAR_api_username=api_xxxxxxxxxxxxxxxxx   # key of the Terraform service account
export TF_VAR_api_secret=<secret>

terraform init
terraform apply

terraform output auth_username
terraform output -raw secret        # new secret for the service account
terraform output next_rotation
```

Force a rotation right away:

```bash
terraform apply -replace=time_rotating.key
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
a valid file is always left behind.

Force a rotation of the own key right away:

```bash
terraform apply -replace='time_rotating.own_key[0]'
```

> **Caution:** The file in `credentials_dir` is the only way in. If it gets lost (or the key expires
> because no `apply` ran), you have to create a new key for the Terraform service account in the
> Console and bootstrap again with `TF_VAR_api_*`. `.credentials/` is excluded via `.gitignore`.
> In CI pipelines the directory must persist between runs, e.g. in a secret store.

You can test the new key against the PCE:

```bash
curl -u "$(terraform output -raw auth_username):$(terraform output -raw secret)" \
  "https://<pce-host>/api/v2/orgs/<org_id>/labels?max_results=1"
```

## Important

- **The state contains the secret in plain text.** Never commit `terraform.tfstate` (see `.gitignore`).
  For long-term use, use an encrypted remote backend.
- Without the state, Terraform no longer knows the key. In that case delete the key by hand in the Console.
- If someone deletes the Terraform-managed key by hand, Terraform does not notice. Single keys cannot be
  read via the API, so the configuration only reads the service account.
  Fix: `terraform apply -replace=time_rotating.key`.
- `expires_in_seconds` must not exceed `max_expiration_in_seconds` from `GET /api/public/v3/settings/api_keys`.
- `Mastercard/restapi` 3.0.0 failed when reading a key back, so the provider is pinned to `~> 2.0`.
