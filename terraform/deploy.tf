# The stack (Compose file, Collector and LiteLLM config, app sources) is packaged by Terraform,
# stored in S3 and rolled out by an SSM association. Edit a file, run `terraform apply`, and the
# package hash changes, which changes the association and runs it again on the server.
resource "aws_s3_bucket" "package" {
  bucket        = "${var.project}-package-${data.aws_caller_identity.current.account_id}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "package" {
  bucket                  = aws_s3_bucket.package.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "archive_file" "package" {
  type        = "zip"
  source_dir  = "${path.module}/.."
  output_path = "${path.module}/.terraform/package.zip"

  # Everything the server needs is under apps/, litellm/, otel/ and docker-compose.yml.
  excludes = [
    "terraform",
    "dashboards",
    "docs",
    "README.md",
    ".git",
    ".gitignore",
    ".env",
    ".DS_Store",
  ]
}

resource "aws_s3_object" "package" {
  bucket = aws_s3_bucket.package.id
  key    = "package/${data.archive_file.package.output_base64sha256}.zip"
  source = data.archive_file.package.output_path
  etag   = data.archive_file.package.output_md5
}

resource "aws_ssm_association" "deploy" {
  association_name = "${var.project}-deploy"
  name             = "AWS-RunShellScript"

  targets {
    key    = "InstanceIds"
    values = [aws_instance.server.id]
  }

  parameters = {
    commands = templatefile("${path.module}/templates/apply.sh.tftpl", {
      bucket       = aws_s3_bucket.package.id
      object_key   = aws_s3_object.package.key
      package_hash = data.archive_file.package.output_base64sha256
      region       = var.region
      prefix       = var.ssm_parameter_prefix
      environment  = var.environment
    })
  }

  wait_for_success_timeout_seconds = 900

  depends_on = [
    aws_ssm_parameter.litellm_master_key,
    aws_ssm_parameter.postgres_password,
    aws_ssm_parameter.coolfix_db_password,
    aws_ssm_parameter.amp_remote_write_url,
    aws_cloudformation_stack.transaction_search,
  ]
}
