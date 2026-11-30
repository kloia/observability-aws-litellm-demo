-- Demo data. The names, regions and error-code notes are made up and are not a service manual.
CREATE TABLE IF NOT EXISTS technicians (
  id serial PRIMARY KEY,
  name text NOT NULL UNIQUE,
  region text NOT NULL,
  skills text[] NOT NULL,
  active boolean NOT NULL DEFAULT true
);

CREATE TABLE IF NOT EXISTS tickets (
  id serial PRIMARY KEY,
  created_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL DEFAULT 'new',
  customer_name text,
  phone text,
  address text,
  region text,
  brand text,
  model text,
  symptom text,
  preferred_time text,
  category text,
  urgency text,
  technician_id int REFERENCES technicians(id),
  appointment_slot text,
  -- W3C traceparent of the chat request: triage continues that trace.
  trace_context text,
  triaged_at timestamptz
);
-- When a worker claimed the ticket: a claim older than a couple of minutes is treated as abandoned.
ALTER TABLE tickets ADD COLUMN IF NOT EXISTS claimed_at timestamptz;
ALTER TABLE tickets ADD COLUMN IF NOT EXISTS attempts int NOT NULL DEFAULT 0;
CREATE INDEX IF NOT EXISTS tickets_status_idx ON tickets (status);

CREATE TABLE IF NOT EXISTS job_notes (
  id serial PRIMARY KEY,
  ticket_id int NOT NULL REFERENCES tickets(id),
  author text NOT NULL,
  note text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS conversations (
  id bigserial PRIMARY KEY,
  session_id text NOT NULL,
  role text NOT NULL,
  content text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS conversations_session_idx ON conversations (session_id, id);

CREATE TABLE IF NOT EXISTS error_codes (
  brand text NOT NULL,
  code text NOT NULL,
  meaning text NOT NULL,
  first_checks text NOT NULL,
  PRIMARY KEY (brand, code)
);

INSERT INTO technicians (name, region, skills) VALUES
  ('James Carter',  'Camden',    '{split,multi}'),
  ('Emma Hughes',   'Islington', '{split,vrf}'),
  ('Oliver Grant',  'Didsbury',  '{split,gas}'),
  ('Sophie Turner', 'Edgbaston', '{split,multi,gas}'),
  ('Daniel Moore',  'Camden',    '{vrf,gas}'),
  ('Grace Bennett', 'Islington', '{split,gas}')
ON CONFLICT (name) DO NOTHING;

INSERT INTO error_codes (brand, code, meaning, first_checks) VALUES
  ('Daikin', 'E5', 'Compressor motor overcurrent or lock protection',
   'Outdoor fan and condenser cleaning, gas pressure, compressor winding resistance'),
  ('Daikin', 'U4', 'Communication error between the indoor and outdoor unit',
   'Communication cable and terminal connections, board inputs'),
  ('Daikin', 'A3', 'Abnormal drain level',
   'Drain pump, blocked hose, float switch'),
  ('LG', 'CH05', 'Communication error between the indoor and outdoor unit',
   'Communication cable, terminals, outdoor unit board'),
  ('LG', 'CH01', 'Indoor room temperature sensor error',
   'Sensor connection and resistance, indoor unit board'),
  ('Samsung', 'E101', 'Communication error between the indoor and outdoor unit',
   'Communication cable, terminals, board connections'),
  ('Mitsubishi', 'E6', 'No signal received between the indoor and outdoor unit',
   'Connection cable, supply voltage, outdoor unit board')
ON CONFLICT (brand, code) DO NOTHING;
