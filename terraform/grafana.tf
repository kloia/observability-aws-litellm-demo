# AMP stores the metrics the Collector pushes; AMG is the UI. Login is IAM Identity Center only.
resource "aws_prometheus_workspace" "llm" {
  alias = var.project
}

# CreateWorkspace rejects CURRENT_ACCOUNT without a workspace role ARN.
data "aws_iam_policy_document" "grafana_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["grafana.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "grafana" {
  name               = "${var.project}-grafana"
  assume_role_policy = data.aws_iam_policy_document.grafana_assume.json
}

# Read-only access to the one AMP workspace the data source points at.
data "aws_iam_policy_document" "grafana_amp" {
  statement {
    actions   = ["aps:ListWorkspaces"]
    resources = ["*"]
  }

  statement {
    actions = [
      "aps:DescribeWorkspace",
      "aps:QueryMetrics",
      "aps:GetLabels",
      "aps:GetSeries",
      "aps:GetMetricMetadata",
    ]
    resources = [aws_prometheus_workspace.llm.arn]
  }
}

resource "aws_iam_role_policy" "grafana_amp" {
  name   = "${var.project}-grafana-amp"
  role   = aws_iam_role.grafana.id
  policy = data.aws_iam_policy_document.grafana_amp.json
}

# Trace panels run Logs Insights queries on the aws/spans log group; AWS's managed policy is the
# documented one for the CloudWatch data source.
resource "aws_iam_role_policy_attachment" "grafana_cloudwatch" {
  role       = aws_iam_role.grafana.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonGrafanaCloudWatchAccess"
}

resource "aws_grafana_workspace" "llm" {
  name                     = var.project
  account_access_type      = "CURRENT_ACCOUNT"
  authentication_providers = ["AWS_SSO"]
  permission_type          = "SERVICE_MANAGED"
  data_sources             = ["PROMETHEUS", "CLOUDWATCH"]
  role_arn                 = aws_iam_role.grafana.arn

  depends_on = [aws_iam_role_policy.grafana_amp, aws_iam_role_policy_attachment.grafana_cloudwatch]
}

# Used by the Grafana provider in terraform/grafana. Terraform rotates it by replacing the token
# when it expires (maximum 30 days), so nothing long-lived is kept by hand.
resource "aws_grafana_workspace_service_account" "terraform" {
  name         = "terraform"
  grafana_role = "ADMIN"
  workspace_id = aws_grafana_workspace.llm.id
}

resource "aws_grafana_workspace_service_account_token" "terraform" {
  name               = "terraform"
  service_account_id = aws_grafana_workspace_service_account.terraform.service_account_id
  seconds_to_live    = 2592000
  workspace_id       = aws_grafana_workspace.llm.id
}

# Without this the user signs in and sees "no access".
resource "aws_grafana_role_association" "admin" {
  workspace_id = aws_grafana_workspace.llm.id
  role         = "ADMIN"
  user_ids     = [var.grafana_admin_user_id]
}

# Read by the deploy association on the server; not a secret.
resource "aws_ssm_parameter" "amp_remote_write_url" {
  name  = "${var.ssm_parameter_prefix}/amp-remote-write-url"
  type  = "String"
  value = "${aws_prometheus_workspace.llm.prometheus_endpoint}api/v1/remote_write"
}

# The account's X-Ray also holds unrelated traces; this group keeps the Grafana service map to the demo.
resource "aws_xray_group" "coolfix" {
  group_name        = "coolfix"
  filter_expression = "service(\"coolfix-web\") OR service(\"coolfix-web-browser\") OR service(\"coolfix-chatbot\") OR service(\"coolfix-tech-assistant\")"
}

output "xray_group_arn" {
  value = aws_xray_group.coolfix.arn
}
