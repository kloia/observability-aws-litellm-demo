output "dashboards" {
  description = "Dashboard URLs."
  value       = { for k, d in grafana_dashboard.demo : k => d.url }
}
