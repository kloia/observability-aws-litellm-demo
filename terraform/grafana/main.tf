locals {
  region = data.terraform_remote_state.platform.outputs.region
}

# AMP: signed with the workspace role through the AWS SDK credential chain ("default").
# timeInterval matches the 60 s export interval; at Grafana's 15 s default a rate() window holds
# one sample and the panel stays empty.
resource "grafana_data_source" "amp" {
  type       = "prometheus"
  name       = "AMP-obs164"
  uid        = "amp-obs164"
  url        = data.terraform_remote_state.platform.outputs.amp_endpoint
  is_default = true

  json_data_encoded = jsonencode({
    httpMethod    = "POST"
    sigV4Auth     = true
    sigV4AuthType = "default"
    sigV4Region   = local.region
    timeInterval  = "60s"
  })
}

# The fixed uid lets the traces dashboard point at this data source.
resource "grafana_data_source" "cloudwatch" {
  type = "cloudwatch"
  name = "CloudWatch-obs164"
  uid  = "cloudwatch-obs164"

  json_data_encoded = jsonencode({
    authType      = "default"
    defaultRegion = local.region
  })
}

resource "grafana_folder" "obs164" {
  title = "LLM observability"
  uid   = "obs164"
}

# Every dashboards/grafana-*.json file is a dashboard; a new file appears on the next apply.
resource "grafana_dashboard" "demo" {
  for_each = fileset("${path.module}/../../dashboards", "grafana-*.json")

  folder      = grafana_folder.obs164.uid
  overwrite   = true
  config_json = file("${path.module}/../../dashboards/${each.value}")

  depends_on = [grafana_data_source.amp, grafana_data_source.cloudwatch]
}
