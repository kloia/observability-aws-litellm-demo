# Generated once, kept in state, stored encrypted in Parameter Store. The server reads them at deploy
# time. Nothing secret appears in the repository, and the values are not outputs.
resource "random_password" "litellm_master_key" {
  length  = 48
  special = false
}

resource "random_password" "postgres" {
  length  = 32
  special = false
}

resource "random_password" "coolfix_db" {
  length  = 32
  special = false
}

resource "aws_ssm_parameter" "litellm_master_key" {
  name  = "${var.ssm_parameter_prefix}/litellm-master-key"
  type  = "SecureString"
  value = "sk-${random_password.litellm_master_key.result}"
}

resource "aws_ssm_parameter" "postgres_password" {
  name  = "${var.ssm_parameter_prefix}/postgres-password"
  type  = "SecureString"
  value = random_password.postgres.result
}

resource "aws_ssm_parameter" "coolfix_db_password" {
  name  = "${var.ssm_parameter_prefix}/coolfix-db-password"
  type  = "SecureString"
  value = random_password.coolfix_db.result
}
