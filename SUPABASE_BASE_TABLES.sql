-- Base tables for a fresh project. Replaces SUPABASE_SCHEMA.sql and SUPABASE_PHASE2.sql WITHOUT their sample rows.
-- Run this first, then the phase files in order (see SUPABASE_REBUILD_ALL.sql).

CREATE TABLE IF NOT EXISTS contractors (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL,
  initials TEXT NOT NULL,
  code TEXT UNIQUE NOT NULL,
  scope TEXT NOT NULL,
  workers INTEGER NOT NULL,
  insurance TEXT NOT NULL,
  cards TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'ok',
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  safety_score INTEGER
);

CREATE TABLE IF NOT EXISTS permits (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  permit_no TEXT UNIQUE NOT NULL,
  type TEXT NOT NULL,
  contractor_id UUID NOT NULL REFERENCES contractors(id),
  area TEXT NOT NULL,
  risk TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending',
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS badges (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL,
  company TEXT NOT NULL,
  training TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending',
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  id_no TEXT,
  kind TEXT,
  tier TEXT,
  card_no TEXT UNIQUE,
  expiry TEXT,
  role TEXT,
  perms TEXT[] NOT NULL DEFAULT '{}',
  training_status TEXT NOT NULL DEFAULT 'ok'
);

CREATE TABLE IF NOT EXISTS courses (
  code TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  detail TEXT NOT NULL,
  pass_rate INTEGER NOT NULL,
  taken INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS exam_results (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL,
  company TEXT NOT NULL,
  course_code TEXT NOT NULL REFERENCES courses(code),
  taken_on DATE NOT NULL,
  score INTEGER NOT NULL,
  result TEXT NOT NULL,
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS alerts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  title TEXT NOT NULL,
  detail TEXT NOT NULL,
  severity TEXT NOT NULL DEFAULT 'info',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS findings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  category TEXT NOT NULL,
  contractor_id UUID NOT NULL REFERENCES contractors(id),
  found_on DATE NOT NULL DEFAULT CURRENT_DATE,
  resolved BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS monthly_reports (
  month DATE PRIMARY KEY,
  safe_hours INTEGER NOT NULL,
  near_misses INTEGER NOT NULL,
  on_time_close_pct INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS recommendations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  title TEXT NOT NULL,
  detail TEXT NOT NULL,
  priority TEXT NOT NULL DEFAULT 'medium',
  sort INTEGER NOT NULL DEFAULT 0
);

-- Row Level Security is turned on now; the policies themselves are written by the phase files.
ALTER TABLE contractors ENABLE ROW LEVEL SECURITY;
ALTER TABLE permits ENABLE ROW LEVEL SECURITY;
ALTER TABLE badges ENABLE ROW LEVEL SECURITY;
ALTER TABLE courses ENABLE ROW LEVEL SECURITY;
ALTER TABLE exam_results ENABLE ROW LEVEL SECURITY;
ALTER TABLE alerts ENABLE ROW LEVEL SECURITY;
ALTER TABLE findings ENABLE ROW LEVEL SECURITY;
ALTER TABLE monthly_reports ENABLE ROW LEVEL SECURITY;
ALTER TABLE recommendations ENABLE ROW LEVEL SECURITY;
