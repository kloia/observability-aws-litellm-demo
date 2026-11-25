"""Showcase front end: serves the page, forwards chat to the chatbot and browser spans to the Collector."""
import os

import httpx
from fastapi import FastAPI, Request, Response
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

from common import telemetry

app = FastAPI()
telemetry.setup(app)

from common import llm  # noqa: E402

CHATBOT_URL = os.environ["CHATBOT_URL"]
COLLECTOR_URL = os.environ.get("COLLECTOR_URL", "http://otel-collector:4318")
http = llm.http_client(timeout=60.0)  # instrumented: forwards traceparent to the chatbot

app.mount("/static", StaticFiles(directory="static"), name="static")


class ChatIn(BaseModel):
    session_id: str
    message: str


@app.get("/")
def index():
    return FileResponse("static/index.html")


@app.get("/healthz")
def healthz():
    return {"ok": True}


@app.post("/api/chat")
def chat(body: ChatIn):
    try:
        r = http.post(f"{CHATBOT_URL}/chat", json=body.model_dump())
        r.raise_for_status()
    except httpx.HTTPError:
        return JSONResponse({"error": "chatbot unavailable"}, status_code=502)
    return r.json()


@app.post("/otlp/v1/traces")
async def otlp_traces(request: Request):
    # A plain client on purpose: tracing the forwarding of spans would only add noise.
    async with httpx.AsyncClient(timeout=10.0) as c:
        r = await c.post(f"{COLLECTOR_URL}/v1/traces", content=await request.body(),
                         headers={"content-type": request.headers.get("content-type", "application/json")})
    return Response(status_code=r.status_code)
