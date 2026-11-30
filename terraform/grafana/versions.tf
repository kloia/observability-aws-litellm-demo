terraform {
  required_version = ">= 1.5.0"

  required_providers {
    grafana = {
      source  = "grafana/grafana"
      version = "~> 3.0"
    }
  }
}

# The workspace address and token are outputs of the platform stack in ../ (same machine, local state).
data "terraform_remote_state" "platform" {
  backend = "local"

  config = {
    path = "${path.module}/../terraform.tfstate"
  }
}

provider "grafana" {
  url  = "https://${data.terraform_remote_state.platform.outputs.grafana_endpoint}"
  auth = data.terraform_remote_state.platform.outputs.grafana_token
}
