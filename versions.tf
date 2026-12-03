terraform {
  required_version = ">= 1.3"

  required_providers {
    restapi = { source = "Mastercard/restapi", version = "~> 2.0" }
    time    = { source = "hashicorp/time" }
    local   = { source = "hashicorp/local" }
  }
}
