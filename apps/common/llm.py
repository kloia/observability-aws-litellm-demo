"""LLM access for the CoolFix services. Every call goes through LiteLLM, never to Bedrock directly."""
import json
import os

import httpx
from openai import OpenAI
from opentelemetry import trace
from opentelemetry.instrumentation.httpx import HTTPXClientInstrumentor

SERVICE = os.environ.get("OTEL_SERVICE_NAME", "unknown-app")
_tracer = trace.get_tracer("coolfix")


def http_client(timeout: float = 60.0) -> httpx.Client:
    # Instrumenting the client itself (not httpx globally) guarantees a traceparent header goes out.
    client = httpx.Client(timeout=timeout)
    HTTPXClientInstrumentor.instrument_client(client)
    return client


def llm_client() -> OpenAI:
    return OpenAI(
        base_url=os.environ["LLM_BASE_URL"],
        api_key=os.environ["LLM_API_KEY"],
        http_client=http_client(),
        default_headers={"x-app-name": SERVICE},
    )


def run_tools(client: OpenAI, model: str, messages: list, tools: list, handlers: dict,
              max_turns: int = 5, max_tokens: int = 500) -> str:
    """Model turns until it answers without a tool call. Tool errors go back to the model as text."""
    for _ in range(max_turns):
        resp = client.chat.completions.create(
            model=model, max_tokens=max_tokens, user=SERVICE, messages=messages, tools=tools,
        )
        msg = resp.choices[0].message
        if not msg.tool_calls:
            return msg.content or ""
        messages.append(msg)
        for call in msg.tool_calls:
            name = call.function.name
            with _tracer.start_as_current_span(f"tool {name}", attributes={"tool.name": name}) as span:
                try:
                    result = handlers[name](json.loads(call.function.arguments or "{}"))
                except Exception as exc:  # the model decides what to do with a failed tool
                    span.record_exception(exc)
                    span.set_status(trace.Status(trace.StatusCode.ERROR, str(exc)[:200]))
                    result = {"error": str(exc)[:200]}
            messages.append({
                "role": "tool",
                "tool_call_id": call.id,
                "content": json.dumps(result, ensure_ascii=False, default=str),
            })
    return "I could not produce an answer right now, please try again."
