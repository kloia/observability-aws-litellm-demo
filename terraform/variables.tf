variable "region" {
  type        = string
  description = "Region of the demo server and of the Bedrock inference profiles."
  default     = "eu-west-1"
}

variable "project" {
  type        = string
  description = "Value of the Project tag and the name prefix."
  default     = "obs-164-llm-observability"
}

variable "environment" {
  type        = string
  description = "Value of the Environment tag."
  default     = "demo"
}

variable "owner" {
  type        = string
  description = "Value of the Owner tag."
}

variable "cost_center" {
  type        = string
  description = "Value of the CostCenter tag."
}

variable "vpc_id" {
  type        = string
  description = "VPC for the security group."
}

variable "subnet_id" {
  type        = string
  description = "Private subnet with a NAT route. Egress is needed for Bedrock, X-Ray, package repos and SSM."
}

variable "instance_type" {
  type        = string
  description = "Server size. t3.large fits the stack; use t3.xlarge if the load test is CPU bound."
  default     = "t3.large"
}

variable "root_volume_gb" {
  type        = number
  description = "Root volume size in GB."
  default     = 40
}

variable "ssm_parameter_prefix" {
  type        = string
  description = "SSM Parameter Store path the server may read (the generated passwords and the AMP endpoint)."
  default     = "/obs-164"
}

variable "grafana_admin_user_id" {
  type        = string
  description = "IAM Identity Center user id that gets Admin in the Grafana workspace."
}

variable "span_indexing_percentage" {
  type        = number
  description = "Share of spans Transaction Search indexes, 0-100. Unindexed spans are still stored."
  default     = 100
}
