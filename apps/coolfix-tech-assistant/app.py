"""Field assistant for technicians: looks up the ticket and error codes, saves job notes. POST /ask."""
import os

from fastapi import FastAPI
from pydantic import BaseModel

from common import telemetry

app = FastAPI()
telemetry.setup(app, db=True)

from common import db, llm  # noqa: E402

client = llm.llm_client()
MODEL = os.environ.get("LLM_MODEL", "sonnet")

SYSTEM = (
    "You are the field assistant for CoolFix Service technicians. Write short, technical English. "
    "If a ticket number is given, read the ticket with get_ticket. If an error code is asked about, use "
    "search_error_codes; if it is not in the database, say so plainly and do not guess. "
    "If the technician asks you to add a note, use add_job_note."
)

TOOLS = [
    {"type": "function", "function": {
        "name": "get_ticket", "description": "Read a repair ticket.",
        "parameters": {"type": "object", "properties": {"ticket_id": {"type": "integer"}}, "required": ["ticket_id"]}}},
    {"type": "function", "function": {
        "name": "search_error_codes", "description": "Search known error codes by brand and optionally code.",
        "parameters": {"type": "object", "properties": {
            "brand": {"type": "string"}, "code": {"type": "string"}}, "required": ["brand"]}}},
    {"type": "function", "function": {
        "name": "add_job_note", "description": "Add a note to a ticket.",
        "parameters": {"type": "object", "properties": {
            "ticket_id": {"type": "integer"}, "note": {"type": "string"}}, "required": ["ticket_id", "note"]}}},
]


class AskIn(BaseModel):
    technician: str
    question: str
    ticket_id: int | None = None


@app.get("/healthz")
def healthz():
    return {"ok": True}


def get_ticket(args: dict) -> dict:
    with db.connect() as conn:
        row = conn.execute(
            "SELECT id, status, brand, model, symptom, region, category, urgency, appointment_slot "
            "FROM tickets WHERE id = %s", (args["ticket_id"],),
        ).fetchone()
    return row or {"found": False}


def search_error_codes(args: dict) -> dict:
    with db.connect() as conn:
        rows = conn.execute(
            "SELECT code, meaning, first_checks FROM error_codes WHERE brand ILIKE %s AND (%s = '' OR code ILIKE %s)",
            (args["brand"], args.get("code") or "", args.get("code") or ""),
        ).fetchall()
    return {"codes": rows}


@app.post("/ask")
def ask(body: AskIn):
    def add_job_note(args: dict) -> dict:
        with db.connect() as conn:
            conn.execute("INSERT INTO job_notes (ticket_id, author, note) VALUES (%s, %s, %s)",
                         (args["ticket_id"], body.technician, args["note"]))
        return {"ok": True}

    question = body.question if body.ticket_id is None else f"Ticket {body.ticket_id}: {body.question}"
    messages = [{"role": "system", "content": SYSTEM}, {"role": "user", "content": question}]
    answer = llm.run_tools(client, MODEL, messages, TOOLS,
                           {"get_ticket": get_ticket, "search_error_codes": search_error_codes,
                            "add_job_note": add_job_note}, max_tokens=600)
    return {"answer": answer}
