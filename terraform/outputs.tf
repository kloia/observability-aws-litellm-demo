output "instance_id" {
  description = "Use with `aws ssm start-session --target`."
  value       = aws_instance.server.id
}

output "role_name" {
  description = "Instance role holding the Bedrock invoke permission."
  value       = aws_iam_role.server.name
}

output "ssm_parameter_prefix" {
  description = "Parameters the server reads at deploy time."
  value       = var.ssm_parameter_prefix
}

output "grafana_url" {
  description = "Amazon Managed Grafana workspace URL (sign in with IAM Identity Center)."
  value       = "https://${aws_grafana_workspace.llm.endpoint}"
}

output "grafana_workspace_id" {
  description = "Used by scripts/grafana-setup.sh."
  value       = aws_grafana_workspace.llm.id
}

output "amp_workspace_id" {
  description = "Amazon Managed Service for Prometheus workspace id."
  value       = aws_prometheus_workspace.llm.id
}

output "amp_endpoint" {
  description = "AMP query endpoint, used as the Grafana data source URL."
  value       = aws_prometheus_workspace.llm.prometheus_endpoint
}
