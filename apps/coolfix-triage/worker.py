"""Back-office worker: classifies new tickets and assigns a technician. Polls the database."""
import os
import time

from opentelemetry import context, propagate, trace
from opentelemetry.instrumentation.utils import suppress_instrumentation

from common import telemetry

telemetry.setup(db=True)

from common import db, llm  # noqa: E402

client = llm.llm_client()
tracer = trace.get_tracer("coolfix-triage")
MODEL = os.environ.get("LLM_MODEL", "haiku")
POLL_SECONDS = int(os.environ.get("POLL_SECONDS", "30"))

SYSTEM = (
    "Sen CoolFix Servis'in triage asistanısın. Kayıt bilgisine göre arıza kategorisini "
    "(soğutmuyor, su damlatıyor, gürültü, hata kodu, çalışmıyor, gaz kaçağı şüphesi, diğer) ve aciliyeti "
    "(düşük, orta, yüksek) belirle. find_available_technician ile bölgeye uygun bir teknisyen bul, "
    "ardından update_ticket ile kaydı güncelle. Gaz kaçağı şüphesinde 'gaz' becerisi iste, aksi halde 'split'. "
    "Bölgede uygun teknisyen yoksa technician_id vermeden update_ticket çağır ve appointment_slot olarak 'teknisyen aranıyor' yaz."
)

TOOLS = [
    {"type": "function", "function": {
        "name": "find_available_technician",
        "description": "Find active technicians in a region with a skill (split, multi, vrf, gaz).",
        "parameters": {"type": "object", "properties": {
            "region": {"type": "string"}, "skill": {"type": "string"}}, "required": ["region", "skill"]}}},
    {"type": "function", "function": {
        "name": "update_ticket",
        "description": "Save the classification and the assignment on the ticket.",
        "parameters": {"type": "object", "properties": {
            "category": {"type": "string"}, "urgency": {"type": "string"},
            "technician_id": {"type": "integer", "description": "Omit when no technician is available."},
            "appointment_slot": {"type": "string"}},
            "required": ["category", "urgency", "appointment_slot"]}}},
]


def claim_one():
    # The poll itself is not traced: an idle worker would otherwise add a span every few seconds.
    # A ticket stuck in 'triaging' (worker restarted mid-run) is picked up again after two minutes.
    with suppress_instrumentation(), db.connect() as conn:
        # Three tries at most: a ticket that keeps failing must not loop on the model forever.
        conn.execute(
            """UPDATE tickets SET status = 'triage_failed'
               WHERE status = 'triaging' AND attempts >= 3
                 AND (claimed_at IS NULL OR claimed_at < now() - interval '2 minutes')"""
        )
        return conn.execute(
            """UPDATE tickets SET status = 'triaging', claimed_at = now(), attempts = attempts + 1
               WHERE id = (SELECT id FROM tickets
                           WHERE status = 'new'
                              OR (status = 'triaging' AND attempts < 3
                                  AND (claimed_at IS NULL OR claimed_at < now() - interval '2 minutes'))
                           ORDER BY id FOR UPDATE SKIP LOCKED LIMIT 1)
               RETURNING *"""
        ).fetchone()


def triage(ticket: dict):
    def find_available_technician(args: dict) -> dict:
        with db.connect() as conn:
            rows = conn.execute(
                "SELECT id, name, region, skills FROM technicians "
                "WHERE active AND region ILIKE %s AND %s = ANY(skills) ORDER BY id LIMIT 3",
                (args["region"], args["skill"]),
            ).fetchall()
        return {"technicians": rows}

    def update_ticket(args: dict) -> dict:
        with db.connect() as conn:
            conn.execute(
                """UPDATE tickets SET category = %s, urgency = %s, technician_id = %s, appointment_slot = %s,
                          status = CASE WHEN %s IS NULL THEN 'unassigned' ELSE 'assigned' END,
                          triaged_at = now() WHERE id = %s""",
                (args["category"], args["urgency"], args.get("technician_id"), args["appointment_slot"],
                 args.get("technician_id"), ticket["id"]),
            )
        return {"ok": True}

    info = {k: ticket[k] for k in ("brand", "model", "symptom", "region", "preferred_time")}
    messages = [{"role": "system", "content": SYSTEM},
                {"role": "user", "content": f"Kayıt {ticket['id']}: {info}"}]
    llm.run_tools(client, MODEL, messages, TOOLS,
                  {"find_available_technician": find_available_technician, "update_ticket": update_ticket})

    # The model sometimes ends without saving anything; park the ticket for a person instead of retrying.
    with db.connect() as conn:
        conn.execute("UPDATE tickets SET status = 'unassigned', triaged_at = now() "
                     "WHERE id = %s AND status = 'triaging'", (ticket["id"],))


def main():
    while True:
        ticket = claim_one()
        if ticket is None:
            time.sleep(POLL_SECONDS)
            continue

        # Continue the trace of the chat request that opened this ticket.
        parent = propagate.extract({"traceparent": ticket["trace_context"]}) if ticket["trace_context"] else None
        token = context.attach(parent) if parent is not None else None
        try:
            with tracer.start_as_current_span("triage ticket", attributes={"ticket.id": ticket["id"]}) as span:
                try:
                    triage(ticket)
                except Exception as exc:
                    span.record_exception(exc)
                    span.set_status(trace.Status(trace.StatusCode.ERROR, str(exc)[:200]))
                    with db.connect() as conn:
                        conn.execute("UPDATE tickets SET status = 'triage_failed' WHERE id = %s", (ticket["id"],))
        finally:
            if token is not None:
                context.detach(token)


if __name__ == "__main__":
    main()
