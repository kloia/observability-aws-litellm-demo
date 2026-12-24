---
title: "LLM Observability on IBM Instana: Tokens, Cost, Latency and Tool Calls for Applications Behind LiteLLM and Amazon Bedrock"
author: Prepared by kloia
date: 24 December 2026
template: general
---

# Why this build

The first post in this series answered three questions about an LLM application using only AWS services: which application spends the tokens, what one request costs, and where the time goes. This post answers the same questions on IBM Instana, using the same demo and the same traffic.

The demo is a fictional air-conditioner repair service called CoolFix. Three small applications (a chatbot, a technician assistant and a ticket triage worker) call Amazon Bedrock through a LiteLLM proxy. The only new part is a second destination for the telemetry. The applications and LiteLLM do not change. One OpenTelemetry Collector sends a copy of the traces and the token metrics to Instana's Gen AI observability pages.

All files are in the repository: [github.com/kloia/observability-aws-litellm-demo](https://github.com/kloia/observability-aws-litellm-demo). The Instana additions live in the [`instana/`](https://github.com/kloia/observability-aws-litellm-demo/tree/main/instana) folder. Paths below are relative to the repository root. No Instana agent is installed anywhere: the data arrives over OTLP, with the tenant's agent key as the only credential.

# Architecture

![Architecture: apps call LiteLLM and Bedrock; the Collector sends traces and gen_ai metrics to Instana](images/architecture-instana.png)

| Component | Role |
|---|---|
| CoolFix apps | Chatbot (`haiku`), technician assistant (`sonnet`), triage worker (`sonnet-4-5`) |
| LiteLLM | One gateway in front of Bedrock; emits a span and `gen_ai.*` metrics for every request |
| OpenTelemetry Collector | Receives OTLP, shapes it for Instana, keeps the AWS pipelines from the first post |
| IBM Instana | Gen AI observability: Summary, Traces, Smart Alerts, pricing |

# What Instana needs

Instana's Gen AI pages are strict about what they read. Three findings from the first run decided the design.

1. **Traces alone fill almost nothing.** With only spans sent, the Gen AI Summary and the Traces tab stayed empty. The Summary is built from `gen_ai.*` metrics, so LiteLLM's metrics have to arrive too.
2. **The resource must be tagged.** A service is listed on the Gen AI pages only when its resource carries `INSTANA_PLUGIN=genai`.
3. **Names must match Instana's.** Instana groups by `gen_ai.provider.name` and `gen_ai.response.model`, while LiteLLM emits `gen_ai.system` and `gen_ai.request.model`. The Collector copies one to the other.

# Step 1: Find your OTLP endpoint

Instana accepts OTLP directly on the tenant's regional endpoint, authenticated with the agent key in the `x-instana-key` header. The region is not obvious from the UI. We found ours by sending one real span over HTTP to each regional endpoint and keeping the one that answered `200`; the others returned `403`. Ours was `otlp-green-saas.instana.io:4317`. Use the endpoint that matches your own tenant.

Keep the key out of files. In this build both values are environment variables read by the Collector:

```bash
INSTANA_OTLP_ENDPOINT=<your-region>.instana.io:4317
INSTANA_AGENT_KEY=<read from your secret store>
```

# Step 2: Add the Instana pipelines

The Collector configuration is [`instana/otel-collector-instana.yaml`](https://github.com/kloia/observability-aws-litellm-demo/blob/main/instana/otel-collector-instana.yaml). It is the configuration from the first post plus two pipelines. A team that only wants Instana can delete the X-Ray and Prometheus parts.

![Two Collector pipelines: traces/instana and metrics/genai](images/collector-pipelines-instana.png)

**The exporter.** A plain OTLP gRPC exporter with the agent key as a header and retries on failure:

```yaml
otlp_grpc/instana:
  endpoint: ${env:INSTANA_OTLP_ENDPOINT}
  headers:
    x-instana-key: ${env:INSTANA_AGENT_KEY}
```

**The trace pipeline** tags the resource, renames the model span after the calling application and model, and marks tool calls:

```yaml
traces/instana:
  receivers: [otlp]
  processors: [memory_limiter, resource, resource/genai, transform/genai_spans, transform/tool_spans, batch]
  exporters: [otlp_grpc/instana]
```

`resource/genai` sets `INSTANA_PLUGIN=genai`. `transform/genai_spans` names LiteLLM's request span `coolfix-chatbot haiku` instead of `litellm_request`, using the calling application LiteLLM already records and the model name the application asked for. `transform/tool_spans` sets `traceloop.span.kind=tool` on every span named `tool <name>`, which is what Instana's tool metrics count.

**The metric pipeline** keeps only `gen_ai.*`, translates the names, and removes labels that would create one series per request:

```yaml
metrics/genai:
  receivers: [otlp]
  processors: [memory_limiter, resource, resource/genai, filter/gen_ai_only, transform/genai_metrics, metricstransform/genai, cumulativetodelta/genai, batch]
  exporters: [otlp_grpc/instana]
```

The last processor matters more than it looks. LiteLLM exports cumulative counters every 60 seconds. Instana treated each export as new usage until we converted them to per-interval deltas with `cumulativetodelta`.

# Step 3: Switch the stack over

The overlay [`instana/docker-compose.instana.yaml`](https://github.com/kloia/observability-aws-litellm-demo/blob/main/instana/docker-compose.instana.yaml) points the Collector at the new file, passes the two variables, and turns on LiteLLM's metrics:

```bash
docker compose -f docker-compose.yml -f instana/docker-compose.instana.yaml up -d
```

LiteLLM's metrics are off by default, so the overlay sets `LITELLM_OTEL_INTEGRATION_ENABLE_METRICS` and a 60-second export interval. The Collector reads its configuration through a bind mount, so a later edit needs `docker compose restart otel-collector`.

Verify before you open the UI. The Collector log should show both pipelines starting and no export errors:

```bash
docker compose logs otel-collector --since 5m | grep -iE "error|instana|Everything is ready"
```

# Step 4: What Instana shows

Open **Gen AI observability** in the Instana sidebar. The traffic behind these screens is about 70 LLM calls from the three applications, plus ten repair tickets that the triage worker handled.

## Summary

![Gen AI Summary: calls, tokens, estimated cost, and token and cost charts](images/genai-summary-top.jpg)

The top of the Summary answers the cost question in one screen: calls, input and output tokens, estimated cost and latency, each with a time chart. For this run, 70 calls cost about USD 0.22.

![Summary: top gen AI services, top traces and the models table](images/genai-summary-traces-services.jpg)

The **Models** table splits the same numbers by model: Haiku 4.5 handled 28 calls for the chatbot, Sonnet 4.6 handled 24 for the technician assistant and Sonnet 4.5 handled 18 for the triage worker.

## Tool metrics

![Models table and tool metrics: 5 tools, 18 calls, no errors](images/genai-models-tools.jpg)

Tool metrics count the calls the applications make while answering, such as looking up an error code or updating a ticket. The demo applications wrap each tool call in its own span, and `transform/tool_spans` is what makes Instana recognise them. Without that one rule the Tool section stays empty.

## Traces

![Traces tab: one row per request with prompt, response, duration and total tokens](images/genai-traces.jpg)

Each request is one row: the calling service, the first words of the prompt and the answer, duration and total tokens. A slow request is visible at a glance. In the screenshot, a Carrier compressor question took 5.8 s while a Hitachi question took 0.7 s, with a similar number of tokens, so the difference is the model's response time, not the prompt size.

## One request end to end

![Trace waterfall: coolfix-tech-assistant, the LiteLLM proxy and Bedrock](images/trace-waterfall.jpg)

Open a trace in Analytics and the waterfall shows the same path as the first post: the application span, the LiteLLM proxy and the Bedrock call. This request took 2.22 s across 20 sub calls, with no errors. Read the bars from the top: every bar sits inside the bar of the service that called it.

# Step 5: Put a price on tokens

Instana multiplies token counts by a price per model. Its built-in list covers Bedrock models, but under the plain id `claude-sonnet-4-5-20250929-v1:0`. Our applications call the EU inference profile, `eu.anthropic.claude-sonnet-4-5-20250929-v1:0`, so the names do not match and the cost column showed a dash.

![Pricing configuration: custom entries for the three eu.anthropic models](images/pricing-config.jpg)

The fix is a custom entry under **Pricing configuration**, with provider *Any*, for each model name your application actually sends. We used the Bedrock on-demand EU prices per million tokens:

| Model | Input | Output |
|---|---|---|
| `eu.anthropic.claude-haiku-4-5-20251001-v1:0` | 1.10 | 5.50 |
| `eu.anthropic.claude-sonnet-4-5-20250929-v1:0` | 3.30 | 16.50 |
| `eu.anthropic.claude-sonnet-4-6` | 3.30 | 16.50 |

Prompt caching and batch inference are priced differently and are not included, so read the result as an estimate.

# Step 6: Smart Alerts on tokens and latency

The Gen AI section has its own **Smart Alerts** tab. We created two, both with a 10-minute window and no notification channel, so nothing is sent until someone attaches one.

![Smart Alerts: token usage and latency](images/smart-alerts.jpg)

| Alert | Metric | Warning | Critical |
|---|---|---|---|
| `[GENAI] LLM call latency high (p90)` | Latency, 90th percentile | 3,000 ms | 5,000 ms |
| `[GENAI] Token usage high (mean)` | Total token count, mean | 150 | 300 |

One detail cost us time. The token alert's preview chart stayed empty with the 90th-percentile aggregation and filled in with **mean**. Pick the aggregation the metric actually supports, and check the preview before you save. The thresholds here are small on purpose, to suit the demo's small prompts. Set yours from a week of real traffic.

# Clean up

```bash
docker compose -f docker-compose.yml up -d
```

Running the base file alone returns the Collector to the AWS-only configuration. Remove the custom pricing entries and the two Smart Alerts in the Instana UI if the tenant is shared. If you created a test cloud server for this, stop it, because the instance and the Bedrock calls are the only things that cost money.

# What broke when we ran it for real

**The Summary was empty.** We sent traces first. Spans reached Instana and the Traces tab was still empty, because the Gen AI pages need `gen_ai.*` metrics as well. Enabling LiteLLM's metrics and adding `metrics/genai` fixed it.

**The Collector ignored the new file.** The configuration is a bind mount, and the container read the old content until we restarted it.

**A nested mount failed.** Mounting the Instana folder under an existing read-only mount produced "read-only file system". Mounting it at its own path, `/etc/otelcol-instana`, solved it.

**Sonnet 4.5 had no cost.** The model id did not match Instana's built-in list. A custom pricing entry fixed it.

**Tool metrics were zero.** Instana only counts spans tagged as tools. One transform rule added the tag.

**The token alert preview was empty.** The aggregation was wrong for that metric. Mean worked.

The lesson matches the first post: every failure was quiet. Nothing crashed. A page was empty, a column showed a dash, a preview drew nothing. After each change, look at the page that consumes the data.

# Limitations worth knowing

- **The applications are not listed as Gen AI services.** The Summary's service list is built from metrics, and LiteLLM's metrics carry no application label, so the only listed service is the LiteLLM proxy. The applications do appear in the Traces tab, in the service column, and as the first hop of every call chain. We tried moving the model span into the application's service in the Collector and it did not change the list, so we left it out. Per-application cost is available in the AWS version of this build.
- **Task hierarchy and Trajectory are unavailable.** Instana shows "AI agent framework is not supported" for these applications, which are plain web services without an agent framework. It is expected, and it is not a data problem.

![Task hierarchy view: the AI agent framework is not supported](images/genai-task-hierarchy-unsupported.jpg)

- **Prompts are visible.** The Traces tab lists prompt and response text because LiteLLM exports message content. For production, set `turn_off_message_logging: true`.
- **Old models can linger.** Over a long time range the Models table can still list models from earlier tests, with zero calls.
- **Custom prices are a snapshot.** They are typed into Instana by hand and do not follow Bedrock price changes.
- **This is a demo topology.** One host runs the stack with no high availability. Reuse the Collector configuration, not the topology.

# Conclusion

Instana can be a second window on the same LLM telemetry without touching an application. The work is in the Collector: tag the resource, translate a few attribute names, send LiteLLM's metrics as well as its traces, and mark tool spans. After that, the Summary shows tokens, cost and latency per model, the Traces tab shows each request, and Smart Alerts watch the numbers that matter. The per-application view is the one place where the AWS build is ahead, and the limitation above says why.

# FAQ

**Do I need an Instana agent?**
No. The Collector sends OTLP straight to the tenant's endpoint with the agent key. No agent is installed on the host.

**Do I have to change my applications?**
No. LiteLLM already produces the spans and metrics, and each application passes its name in the `user` field of the request. The only application-side detail is tool calls wrapped in spans named `tool <name>`.

**Why does the Summary need metrics as well as traces?**
The Summary reads `gen_ai.*` metrics for tokens, cost and latency. Spans alone populate trace views but leave the Summary empty.

**Why is the cost empty for my model?**
Instana matches the model name exactly. If your application sends a provider-specific id, such as an inference profile name, add a custom entry under Pricing configuration with that exact name.

**Can I send to Instana and AWS at the same time?**
Yes. This build does. The Collector's original pipelines stay as they are, and the two Instana pipelines read the same OTLP input.

# References

- Companion repository: [github.com/kloia/observability-aws-litellm-demo](https://github.com/kloia/observability-aws-litellm-demo)
- First post in this series: AWS-Native LLM Observability with OpenTelemetry (same repository, `docs/blog/`)
- IBM Instana documentation: [ibm.com/docs/en/instana-observability](https://www.ibm.com/docs/en/instana-observability)
- OpenTelemetry Collector: [opentelemetry.io/docs/collector](https://opentelemetry.io/docs/collector/)
- LiteLLM OpenTelemetry integration: [docs.litellm.ai](https://docs.litellm.ai/)
