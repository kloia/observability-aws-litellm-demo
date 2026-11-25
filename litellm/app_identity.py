"""Gateway-side telemetry LiteLLM does not emit itself. The apps are not changed.

1. Stamps the calling app on LiteLLM's root span, so the Collector can name traces after the app.
   The root span is never renamed here: LiteLLM closes it by matching its name.
2. Emits a synthetic CLIENT span for the calling app (`litellm.caller_service`) when the request
   has no traceparent: the root span then has no caller and Instana lists only litellm-proxy as a
   Gen AI service. The Collector moves this span into the app's service and makes it the root's
   parent. Its duration is the gateway's, without the app-side network time. With a traceparent
   LiteLLM joins the app's own trace and nothing is added.
3. Emits a `<tool>.tool` span for each tool result an app sends back. Instana's Gen AI page counts
   a call as a tool call by `traceloop.span.kind=tool`. The gateway never sees the tool run, so
   the span is inferred: it starts when the model's response asked for the tool and ends when the
   result arrives, which is tool time plus the app's own handling.
"""
import time
from collections import OrderedDict

from litellm.integrations.custom_logger import CustomLogger

_MAX_TRACKED = 2000
_MAX_TEXT = 1000


def _app_identity(user_api_key_dict, data: dict) -> str | None:
    # A per-app virtual key is the identity that needs no app change; `user` and the header are
    # fallbacks for setups that share one key.
    alias = getattr(user_api_key_dict, "key_alias", None)
    if alias:
        return alias
    if data.get("user"):
        return str(data["user"])
    headers = (data.get("proxy_server_request") or {}).get("headers") or {}
    return headers.get("x-app-name")


def _has_traceparent(data: dict) -> bool:
    headers = (data.get("proxy_server_request") or {}).get("headers") or {}
    return any(str(k).lower() == "traceparent" for k in headers)


def _root_span(data: dict):
    for key in ("metadata", "litellm_metadata"):
        span = (data.get(key) or {}).get("litellm_parent_otel_span")
        if span is not None:
            return span
    return None


def _otel_tracer():
    import litellm
    from litellm.integrations.opentelemetry import OpenTelemetry

    for cb in [*litellm.callbacks, *litellm._async_success_callback, *litellm.success_callback]:
        if isinstance(cb, OpenTelemetry):
            return cb.tracer
    return None


def _get(obj, key):
    return obj.get(key) if isinstance(obj, dict) else getattr(obj, key, None)


def _text(content) -> str:
    if isinstance(content, list):
        content = " ".join(str(_get(p, "text") or "") for p in content)
    return str(content or "")[:_MAX_TEXT]


def _remember(store: OrderedDict, key, value):
    store[key] = value
    while len(store) > _MAX_TRACKED:
        store.popitem(last=False)


class AppIdentity(CustomLogger):
    def __init__(self):
        super().__init__()
        self._requested = OrderedDict()  # tool_call_id -> (name, arguments, requested_at_ns)
        self._emitted = OrderedDict()  # tool_call_ids already turned into spans
        self._callers = OrderedDict()  # root span id -> open synthetic caller span

    def _start_caller_span(self, root, app: str, model: str | None):
        tracer = _otel_tracer()
        if tracer is None:
            return
        from opentelemetry import trace
        from opentelemetry.trace import SpanKind

        # Created as the root's child only to share its trace id; the Collector inverts the link.
        caller = tracer.start_span(
            f"{app} {model}" if model else app,
            context=trace.set_span_in_context(root),
            kind=SpanKind.CLIENT,
            start_time=getattr(root, "start_time", None) or time.time_ns(),
            attributes={"litellm.caller_service": app, "litellm.synthetic": True},
        )
        root.set_attribute("litellm.parent_span_id", format(caller.get_span_context().span_id, "016x"))
        key = root.get_span_context().span_id
        self._callers[key] = caller
        while len(self._callers) > _MAX_TRACKED:
            _, stale = self._callers.popitem(last=False)
            stale.end()

    def _end_caller_span(self, kwargs):
        meta = (kwargs.get("litellm_params") or {}).get("metadata") or {}
        root = meta.get("litellm_parent_otel_span")
        if root is None:
            return
        caller = self._callers.pop(root.get_span_context().span_id, None)
        if caller is not None:
            caller.end()

    async def async_log_success_event(self, kwargs, response_obj, start_time, end_time):
        self._end_caller_span(kwargs)

    async def async_log_failure_event(self, kwargs, response_obj, start_time, end_time):
        self._end_caller_span(kwargs)

    # Runs before the response goes back to the app. The async success log runs later, after the
    # app has often already sent the tool result, so it would miss the start time.
    async def async_post_call_success_hook(self, data, user_api_key_dict, response):
        try:
            message = response.choices[0].message
        except (AttributeError, IndexError, TypeError):
            return response
        now = time.time_ns()
        for call in _get(message, "tool_calls") or []:
            fn = _get(call, "function")
            _remember(self._requested, _get(call, "id"), (_get(fn, "name"), _get(fn, "arguments"), now))
        return response

    async def async_pre_call_hook(self, user_api_key_dict, cache, data, call_type):
        span = _root_span(data)
        if span is None or not span.is_recording():
            return data

        app = _app_identity(user_api_key_dict, data)
        if app:
            span.set_attribute("litellm.app_name", app)
        if data.get("model"):
            span.set_attribute("litellm.model_group", str(data["model"]))

        try:
            # An app that sends traceparent is already the root's parent; the synthetic caller
            # would replace that real link, so it is only for apps that send none.
            if app and not _has_traceparent(data):
                self._start_caller_span(span, app, data.get("model"))
            self._emit_tool_spans(span, data, app)
        except Exception:  # telemetry must never fail a request
            pass
        return data

    def _emit_tool_spans(self, root, data: dict, app: str | None):
        messages = data.get("messages") or []
        results = [m for m in messages if _get(m, "role") == "tool"
                   and _get(m, "tool_call_id") not in self._emitted]
        if not results:
            return
        tracer = _otel_tracer()
        if tracer is None:
            return

        from opentelemetry import trace
        from opentelemetry.trace import Status, StatusCode

        # Name and arguments for calls the cache missed come from the assistant message.
        asked = {}
        for m in messages:
            for call in _get(m, "tool_calls") or []:
                fn = _get(call, "function")
                asked[_get(call, "id")] = (_get(fn, "name"), _get(fn, "arguments"))

        now = time.time_ns()
        ctx = trace.set_span_in_context(root)
        for m in results:
            call_id = _get(m, "tool_call_id")
            name, args, started = self._requested.pop(call_id, (None, None, None))
            if name is None:
                name, args = asked.get(call_id, ("unknown", None))
            result = _text(_get(m, "content"))

            attrs = {
                "traceloop.span.kind": "tool",
                "gen_ai.operation.name": "execute_tool",
                "gen_ai.tool.name": name or "unknown",
                "gen_ai.tool.call.id": str(call_id),
                "gen_ai.tool.call.arguments": _text(args),
                "gen_ai.tool.call.result": result,
                # The duration is a gap between two requests, not a measured run.
                "litellm.tool.duration_inferred": started is not None,
            }
            if app:
                attrs["litellm.app_name"] = app
            tool_span = tracer.start_span(f"{name or 'unknown'}.tool", context=ctx,
                                          start_time=started or now, attributes=attrs)
            # Gateway-side guess: a result that reads as an error is marked as one.
            if result.lower().startswith("error") or '"error"' in result.lower():
                tool_span.set_attribute("error.type", "tool_error")
                tool_span.set_status(Status(StatusCode.ERROR, result[:200]))
            tool_span.end(end_time=now)
            _remember(self._emitted, call_id, True)


proxy_handler_instance = AppIdentity()
