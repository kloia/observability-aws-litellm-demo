"""Customer-facing assistant: collects the fault details, then opens a ticket. POST /chat."""
import os

from fastapi import FastAPI
from opentelemetry import propagate
from pydantic import BaseModel

from common import telemetry

app = FastAPI()
telemetry.setup(app, db=True)

from common import db, llm  # noqa: E402  (after telemetry so the instrumentors are active)

client = llm.llm_client()
MODEL = os.environ.get("LLM_MODEL", "haiku")

SYSTEM = (
    "You are the customer support assistant of CoolFix Service. You take air conditioner repair tickets. "
    "Write short, polite, plain English. Find out, in this order: the brand and model of the unit, the symptom "
    "(and the error code if there is one), full name, phone number, address (including the district), and a "
    "convenient day and time. "
    "If the customer mentions an error code, use the lookup_error_code tool. "
    "If the customer gives all the details in one message, call create_ticket straight away without more questions. "
    "When everything is known, call create_ticket, then say 'Your repair ticket has been created' and give the ticket number. "
    "Do not invent information you do not have, and do not promise a price or a warranty. "
    "Reply in plain text only: no markdown, no asterisks, no bullet symbols."
)

TOOLS = [
    {"type": "function", "function": {
        "name": "lookup_error_code",
        "description": "Look up what a brand's air-conditioner error code means.",
        "parameters": {"type": "object", "properties": {
            "brand": {"type": "string"}, "code": {"type": "string"}}, "required": ["brand", "code"]}}},
    {"type": "function", "function": {
        "name": "create_ticket",
        "description": "Open a repair ticket once every detail is known.",
        "parameters": {"type": "object", "properties": {
            "customer_name": {"type": "string"}, "phone": {"type": "string"},
            "address": {"type": "string"}, "region": {"type": "string", "description": "District, e.g. Camden"},
            "brand": {"type": "string"}, "model": {"type": "string"},
            "symptom": {"type": "string"}, "preferred_time": {"type": "string"}},
            "required": ["customer_name", "phone", "address", "region", "brand", "model", "symptom", "preferred_time"]}}},
]


class ChatIn(BaseModel):
    session_id: str
    message: str


@app.get("/healthz")
def healthz():
    return {"ok": True}


def lookup_error_code(args: dict) -> dict:
    with db.connect() as conn:
        row = conn.execute(
            "SELECT meaning, first_checks FROM error_codes WHERE brand ILIKE %s AND code ILIKE %s",
            (args["brand"], args["code"]),
        ).fetchone()
    return row or {"found": False}


@app.post("/chat")
def chat(body: ChatIn):
    created = []

    def create_ticket(args: dict) -> dict:
        if created:  # the model asked twice in one turn
            return {"ticket_id": created[0]}
        carrier: dict = {}
        propagate.inject(carrier)
        with db.connect() as conn:
            row = conn.execute(
                """INSERT INTO tickets (customer_name, phone, address, region, brand, model, symptom,
                                        preferred_time, trace_context)
                   VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s) RETURNING id""",
                (args["customer_name"], args["phone"], args["address"], args["region"], args["brand"],
                 args["model"], args["symptom"], args["preferred_time"], carrier.get("traceparent")),
            ).fetchone()
        created.append(row["id"])
        return {"ticket_id": row["id"]}

    with db.connect() as conn:
        rows = conn.execute(
            "SELECT role, content FROM conversations WHERE session_id = %s ORDER BY id DESC LIMIT 20",
            (body.session_id,),
        ).fetchall()
    history = [{"role": r["role"], "content": r["content"]} for r in reversed(rows)]

    messages = [{"role": "system", "content": SYSTEM}, *history, {"role": "user", "content": body.message}]
    reply = llm.run_tools(client, MODEL, messages, TOOLS,
                          {"lookup_error_code": lookup_error_code, "create_ticket": create_ticket})

    with db.connect() as conn:
        conn.execute(
            "INSERT INTO conversations (session_id, role, content) VALUES (%s, 'user', %s), (%s, 'assistant', %s)",
            (body.session_id, body.message, body.session_id, reply),
        )
    return {"reply": reply, "ticket_id": created[0] if created else None}
