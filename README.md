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

- AWS SSO session, Terraform, `jq`, `yq`, `awscurl`, AWS Session Manager plugin.
- Region `eu-west-1`; Bedrock model access for Claude Haiku and Sonnet.
- A Grafana admin: IAM Identity Center user id (`grafana_admin_user_id`).

## Steps

1. Infrastructure (EC2 with SSM only, AMP, AMG, X-Ray group, IAM):

   ```bash
   cd terraform
   cp terraform.tfvars.example terraform.tfvars   # fill vpc_id, subnet_id, grafana_admin_user_id
   terraform init && terraform apply
   ```

2. X-Ray OTLP needs CloudWatch Transaction Search (account-wide, takes about 6 minutes):

   ```bash
   scripts/enable-transaction-search.sh --apply
   # undo: scripts/enable-transaction-search.sh --rollback --apply
   ```

3. Secrets into SSM, then ship and start the stack:

   ```bash
   scripts/put-secrets.sh --help
   scripts/deploy.sh --instance-id "$(terraform -chdir=terraform output -raw instance_id)" --apply
   ```

4. Grafana data sources and dashboards (`dashboards/grafana-*.json`):

   ```bash
   scripts/grafana-setup.sh \
     --workspace-id "$(terraform -chdir=terraform output -raw grafana_workspace_id)" \
     --amp-endpoint "$(terraform -chdir=terraform output -raw amp_endpoint)" \
     --apply
   ```

5. Verify with `scripts/verify.sh`, then use the site in a browser. All traffic comes from real browser sessions; there is no synthetic load.

## Notes

- Collector config is `otel/otel-collector-aws.yaml` (default); `COLLECTOR_CONFIG` selects another.
- AMP data source needs `timeInterval: 60s`, otherwise rate panels stay empty.
- X-Ray panels in Grafana need the X-Ray plugin, which the workspace does not ship; traces are
  viewable in the CloudWatch / X-Ray console.
- Frontend OTel bundle is built in the `coolfix-web` Docker image (versions pinned in
  `apps/coolfix-web/otel/package.json`; "latest" packages are mutually incompatible).
- Message text is never put on spans.
- `terraform destroy` removes AMP and AMG too (metrics and dashboards go; dashboard JSON stays in git).
