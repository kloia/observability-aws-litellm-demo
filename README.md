# observability-aws-litellm-demo

LLM observability entirely on AWS. A fictional air-conditioner repair service ("CoolFix Servis")
calls Amazon Bedrock through a LiteLLM proxy. Everything is OpenTelemetry.

```
browser (OTel JS) ─> coolfix-web ─> coolfix-chatbot ─┐
                                   coolfix-triage ───┼─> LiteLLM :4000 ─> Amazon Bedrock
                                   coolfix-tech-assistant ┘      │
                       Docker Postgres (tickets)                 │ OTLP
                                                                 v
                                                       OTel Collector (SigV4)
                                         traces ──> AWS X-Ray (OTLP endpoint)
                                         metrics ─> Amazon Managed Prometheus ─> Amazon Managed Grafana
```

One chat message is one trace: browser click, web, chatbot, Postgres, LiteLLM, Bedrock, and the
asynchronous triage worker that picks the ticket up later.

## Prerequisites

- AWS SSO session, Terraform 1.9+, the AWS Session Manager plugin.
- Region `eu-west-1`; Bedrock model access for Claude Haiku and Sonnet.
- A Grafana admin: IAM Identity Center user id (`grafana_admin_user_id`).
- CloudWatch Transaction Search must be **off** before the first apply: CloudFormation can only enable it from off, and the setting is account-wide.

## Steps

Everything is Terraform. There are two root modules because the Grafana provider needs a workspace
and a token that exist only after the first one is applied.

1. Platform: server, IAM, AMP, AMG, Transaction Search, secrets, and the deploy of the stack.

   ```bash
   cd terraform
   cp terraform.tfvars.example terraform.tfvars   # fill owner, cost_center, vpc_id, subnet_id, grafana_admin_user_id
   terraform init && terraform apply
   ```

   Editing anything under `apps/`, `litellm/`, `otel/` or `docker-compose.yml` and running `terraform apply`
   again packages the change, uploads it and rolls it out to the server.

2. Grafana content: data sources and dashboards.

   ```bash
   cd grafana
   terraform init && terraform apply
   ```

3. Use the site in a browser through Session Manager port forwarding. All traffic comes from real browser sessions; there is no synthetic load.

   ```bash
   aws ssm start-session --target "$(terraform -chdir=terraform output -raw instance_id)" \
     --document-name AWS-StartPortForwardingSession \
     --parameters '{"portNumber":["8080"],"localPortNumber":["18080"]}'
   ```

## Layout

| Path | What it manages |
|---|---|
| `terraform/` | EC2, IAM, AMP, AMG, X-Ray group, Transaction Search (`transaction_search.tf`), secrets (`secrets.tf`), package and rollout (`deploy.tf`) |
| `terraform/grafana/` | Data sources, folder and dashboards from `dashboards/grafana-*.json` |
| `otel/otel-collector-aws.yaml` | Collector pipelines |
| `litellm/config.yaml` | Models behind the gateway |
| `instana/` | Optional: Collector config and Compose overlay that also send traces and `gen_ai.*` metrics to IBM Instana (see `docs/blog/instana/`) |

## Notes

- Instana: `docker compose -f docker-compose.yml -f instana/docker-compose.instana.yaml up -d` with `INSTANA_OTLP_ENDPOINT` and `INSTANA_AGENT_KEY` set. Its Gen AI Summary needs both traces and metrics.
- AMP data source needs `timeInterval: 60s`, otherwise rate panels stay empty.
- The trace tables query the `aws/spans` log group through the CloudWatch data source; there is no service map.
- Frontend OTel bundle is built in the `coolfix-web` Docker image (versions pinned in
  `apps/coolfix-web/otel/package.json`; "latest" packages are mutually incompatible).
- Message text is never put on spans.
- `terraform destroy` removes AMP and AMG too (metrics and dashboards go; dashboard JSON stays in git). Destroy
  `terraform/grafana` first. The Transaction Search stack is deleted with the platform and turns the setting off.
