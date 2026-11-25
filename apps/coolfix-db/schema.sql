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
  ('Mehmet Kaya',  'Kadıköy',   '{split,multi}'),
  ('Ayşe Demir',   'Beşiktaş',  '{split,vrf}'),
  ('Burak Yıldız', 'Çankaya',   '{split,gaz}'),
  ('Elif Şahin',   'Karşıyaka', '{split,multi,gaz}'),
  ('Can Aydın',    'Kadıköy',   '{vrf,gaz}'),
  ('Zeynep Arslan','Beşiktaş',  '{split,gaz}')
ON CONFLICT (name) DO NOTHING;

INSERT INTO error_codes (brand, code, meaning, first_checks) VALUES
  ('Daikin', 'E5', 'Kompresör motoru aşırı akım veya kilitlenme koruması',
   'Dış ünite fanı ve kondenser temizliği, gaz basıncı, kompresör sargı direnci'),
  ('Daikin', 'U4', 'İç ve dış ünite arasında haberleşme hatası',
   'Haberleşme kablosu ve klemens bağlantıları, kart girişleri'),
  ('Daikin', 'A3', 'Drenaj seviyesi anormal',
   'Drenaj pompası, hortum tıkanıklığı, şamandıra anahtarı'),
  ('LG', 'CH05', 'İç ve dış ünite arasında haberleşme hatası',
   'Haberleşme kablosu, klemens, dış ünite kartı'),
  ('LG', 'CH01', 'İç ünite oda sıcaklık sensörü hatası',
   'Sensör bağlantısı ve direnci, iç ünite kartı'),
  ('Samsung', 'E101', 'İç ve dış ünite arasında haberleşme hatası',
   'Haberleşme kablosu, klemens, kart bağlantıları'),
  ('Mitsubishi', 'E6', 'İç ve dış ünite arasında sinyal alınamıyor',
   'Bağlantı kablosu, besleme gerilimi, dış ünite kartı')
ON CONFLICT (brand, code) DO NOTHING;
