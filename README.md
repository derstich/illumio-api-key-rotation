# Illumio API Key Rotation (Terraform)

Rotiert den API Key eines **Service Accounts** in der Illumio Console (`https://<subdomain>.illumio.ai`)
über die Public REST API v3 (`/api/public/v3/service_accounts/...`).

Der offizielle Provider `illumio/illumio-core` hat keine Resource für Service Accounts oder API Keys.
Deshalb nutzt dieses Script den generischen REST-Provider
[`Mastercard/restapi`](https://registry.terraform.io/providers/Mastercard/restapi) (2.x).

## Funktionsweise

- Der Service Account wird über seinen Namen gesucht.
- Terraform legt einen eigenen API Key an (`POST .../service_accounts/{id}/api_keys`).
- `time_rotating` löst nach `rotation_days` (Standard 80) eine Erneuerung aus. Das nächste `terraform apply`
  danach erzeugt **zuerst** einen neuen Key und löscht **dann** den alten
  (`DELETE .../api_keys?key_ids=...`, `create_before_destroy`).
- Neuer Key und Secret stehen als Outputs bereit.

> **Hinweis:** Die Rotation passiert nicht von selbst. `terraform apply` muss regelmäßig laufen
> (Cron, CI-Pipeline …), spätestens vor Ablauf des Keys (`expires_in_seconds`, Standard 90 Tage).

## Voraussetzungen

- Terraform >= 1.3
- Ein **eigener** Service Account für Terraform mit der Rolle **Global Organization Owner**.
  Er wird über die Console-API angesprochen, nicht über die PCE-API (`/api/v2/orgs/<org_id>/...`).
  Dort sind Service Accounts nicht sichtbar.
- Die API erlaubt pro Service Account maximal **2 gültige Keys**. Das erste `apply` braucht einen freien
  Platz. Für jede **Rotation** darf es neben dem Terraform-Key keinen weiteren gültigen Key geben.
  Manuell erzeugte Keys deshalb löschen, sobald der Terraform-Key im Einsatz ist.

## Verwendung

```bash
cp terraform.tfvars.example terraform.tfvars   # console_url, service_account_name eintragen

export TF_VAR_api_username=api_xxxxxxxxxxxxxxxxx   # Key des Terraform-Service-Accounts
export TF_VAR_api_secret=<secret>

terraform init
terraform apply

terraform output auth_username
terraform output -raw secret        # neues Secret für den Service Account
terraform output next_rotation
```

Rotation sofort erzwingen:

```bash
terraform apply -replace=time_rotating.key
```

Den neuen Key kannst du gegen die PCE testen:

```bash
curl -u "$(terraform output -raw auth_username):$(terraform output -raw secret)" \
  "https://<pce-host>/api/v2/orgs/<org_id>/labels?max_results=1"
```

## Wichtig

- **Der State enthält das Secret im Klartext.** `terraform.tfstate` nie einchecken (siehe `.gitignore`).
  Für den Dauerbetrieb ein verschlüsseltes Remote-Backend verwenden.
- Ohne State kennt Terraform den Key nicht mehr. Dann den Key in der Console von Hand löschen.
- Löscht jemand den von Terraform verwalteten Key von Hand, merkt Terraform das nicht. Einzelne Keys lassen
  sich über die API nicht abfragen, darum liest das Script nur den Service Account.
  Abhilfe: `terraform apply -replace=time_rotating.key`.
- `expires_in_seconds` darf `max_expiration_in_seconds` aus `GET /api/public/v3/settings/api_keys`
  nicht überschreiten.
- `Mastercard/restapi` 3.0.0 hatte beim Einlesen eines Keys einen Fehler. Deshalb ist der Provider auf `~> 2.0` festgelegt.
