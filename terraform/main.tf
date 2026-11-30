data "aws_caller_identity" "current" {}

data "aws_ssm_parameter" "ubuntu_ami" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

# Role for the server. Bedrock is invoke-only; the SSO admin role is denied Bedrock,
# so this role (not a laptop session) is how the demo reaches the model.
data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "server" {
  name               = "${var.project}-server"
  assume_role_policy = data.aws_iam_policy_document.assume.json
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.server.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "server" {
  statement {
    sid = "BedrockInvoke"
    actions = [
      "bedrock:InvokeModel",
      "bedrock:InvokeModelWithResponseStream",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "BedrockDiscovery"
    actions   = ["bedrock:ListInferenceProfiles", "bedrock:GetInferenceProfile"]
    resources = ["*"]
  }

  statement {
    sid       = "WriteMetricsToAmp"
    actions   = ["aps:RemoteWrite"]
    resources = [aws_prometheus_workspace.llm.arn]
  }

  # Collector sends spans to X-Ray's OTLP endpoint (SigV4).
  statement {
    sid       = "WriteTracesToXray"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"]
  }

  statement {
    sid       = "ReadDemoParameters"
    actions   = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
    resources = ["arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${var.ssm_parameter_prefix}/*"]
  }

  statement {
    sid       = "ReadDeployPackage"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.package.arn}/package/*"]
  }
}

resource "aws_iam_role_policy" "server" {
  name   = "${var.project}-server"
  role   = aws_iam_role.server.id
  policy = data.aws_iam_policy_document.server.json
}

resource "aws_iam_instance_profile" "server" {
  name = "${var.project}-server"
  role = aws_iam_role.server.name
}

# No inbound at all: access is SSM Session Manager and port forwarding.
resource "aws_security_group" "server" {
  name        = "${var.project}-server"
  description = "Demo server. No inbound, all outbound."
  vpc_id      = var.vpc_id

  egress {
    description = "All outbound (Bedrock, Instana OTLP, package repos, SSM)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project}-server"
  }
}

resource "aws_instance" "server" {
  ami                    = data.aws_ssm_parameter.ubuntu_ami.value
  instance_type          = var.instance_type
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [aws_security_group.server.id]
  iam_instance_profile   = aws_iam_instance_profile.server.name

  # persistent + stop: an interruption stops the server and keeps the disk,
  # `start-instances` brings it back. Terminate would lose the compose state.
  instance_market_options {
    market_type = "spot"
    spot_options {
      spot_instance_type             = "persistent"
      instance_interruption_behavior = "stop"
    }
  }

  # Hop limit 2, or containers cannot reach IMDS and LiteLLM gets no role credentials.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = var.root_volume_gb
    encrypted   = true
  }

  user_data = file("${path.module}/user_data.sh")

  # A new AMI release must not replace a server that holds demo state.
  lifecycle {
    ignore_changes = [ami, user_data]
  }

  tags = {
    Name = "${var.project}-server"
  }
}
