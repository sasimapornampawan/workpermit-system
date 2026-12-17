-- REBUILD ALL: run this whole file once in the Supabase SQL Editor on a database that was reset with SUPABASE_RESET.sql.
-- Built from the tested phase files in order, without their sample rows. Sections are separated by '-- ===== file'.
-- Storage buckets permit-files and badge-photos are created by the phase files.

-- ===== SUPABASE_BASE_TABLES.sql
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


-- ===== SUPABASE_PHASE3_AUTH.sql
-- Phase 3: login, roles and permissions. Safe to re-run.
-- Roles: safety = จป., contractor = ผู้รับเหมา, area_owner = เจ้าของพื้นที่, manager = ผู้จัดการโรงงาน

CREATE TABLE IF NOT EXISTS profiles (
  id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('safety', 'contractor', 'area_owner', 'manager')),
  contractor_id UUID REFERENCES contractors(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT contractor_needs_company CHECK (role <> 'contractor' OR contractor_id IS NOT NULL)
);

-- SECURITY DEFINER so policies can look up the caller's profile without recursing through RLS.
CREATE OR REPLACE FUNCTION public.my_role() RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT role FROM profiles WHERE id = auth.uid() $$;

CREATE OR REPLACE FUNCTION public.my_contractor_id() RETURNS UUID
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT contractor_id FROM profiles WHERE id = auth.uid() $$;

CREATE OR REPLACE FUNCTION public.my_company() RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT c.name FROM profiles p JOIN contractors c ON c.id = p.contractor_id WHERE p.id = auth.uid() $$;

-- ---------- Permits ----------

CREATE SEQUENCE IF NOT EXISTS permit_no_seq;

ALTER TABLE permits
  ADD COLUMN IF NOT EXISTS detail TEXT,
  ADD COLUMN IF NOT EXISTS start_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS end_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS workers INTEGER,
  ADD COLUMN IF NOT EXISTS created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id);

ALTER TABLE permits ALTER COLUMN permit_no SET DEFAULT
  'WP-' || (EXTRACT(YEAR FROM now() AT TIME ZONE 'Asia/Bangkok')::int + 543)
  || '-' || to_char(now() AT TIME ZONE 'Asia/Bangkok', 'MMDD')
  || '-' || lpad(nextval('permit_no_seq')::text, 3, '0');

CREATE TABLE IF NOT EXISTS permit_approvals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  permit_id UUID NOT NULL REFERENCES permits(id) ON DELETE CASCADE,
  step TEXT NOT NULL CHECK (step IN ('safety', 'area_owner', 'manager')),
  decision TEXT NOT NULL CHECK (decision IN ('approved', 'rejected')),
  decided_by UUID NOT NULL REFERENCES auth.users(id),
  note TEXT,
  decided_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (permit_id, step)
);

-- Approval order: จป. → เจ้าของพื้นที่ → ผู้จัดการ (high-risk only). NULL when nothing is waiting.
CREATE OR REPLACE FUNCTION public.permit_next_step(p permits) RETURNS TEXT
LANGUAGE sql STABLE SET search_path = public
AS $$
  SELECT CASE
    WHEN p.status <> 'pending' THEN NULL
    WHEN NOT EXISTS (SELECT 1 FROM permit_approvals a WHERE a.permit_id = p.id AND a.step = 'safety') THEN 'safety'
    WHEN NOT EXISTS (SELECT 1 FROM permit_approvals a WHERE a.permit_id = p.id AND a.step = 'area_owner') THEN 'area_owner'
    WHEN p.risk = 'สูง' AND NOT EXISTS (SELECT 1 FROM permit_approvals a WHERE a.permit_id = p.id AND a.step = 'manager') THEN 'manager'
  END
$$;

CREATE OR REPLACE FUNCTION public.decide_permit(p_permit_id UUID, p_decision TEXT, p_note TEXT DEFAULT NULL)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_permit permits;
  v_step TEXT;
BEGIN
  IF p_decision NOT IN ('approved', 'rejected') THEN
    RAISE EXCEPTION 'ผลการพิจารณาไม่ถูกต้อง';
  END IF;

  SELECT * INTO v_permit FROM permits WHERE id = p_permit_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบ Permit';
  END IF;

  v_step := permit_next_step(v_permit);
  IF v_step IS NULL THEN
    RAISE EXCEPTION 'Permit นี้ไม่ได้อยู่ในขั้นตอนรออนุมัติ';
  END IF;
  IF my_role() IS DISTINCT FROM v_step THEN
    RAISE EXCEPTION 'บทบาทของคุณไม่มีสิทธิ์อนุมัติขั้นตอนนี้';
  END IF;

  INSERT INTO permit_approvals (permit_id, step, decision, decided_by, note)
  VALUES (p_permit_id, v_step, p_decision, auth.uid(), p_note);

  IF p_decision = 'rejected' THEN
    UPDATE permits SET status = 'rejected' WHERE id = p_permit_id;
  ELSE
    SELECT * INTO v_permit FROM permits WHERE id = p_permit_id;
    IF permit_next_step(v_permit) IS NULL THEN
      UPDATE permits SET status = 'approved' WHERE id = p_permit_id;
    END IF;
  END IF;

  RETURN (SELECT status FROM permits WHERE id = p_permit_id);
END
$$;

REVOKE ALL ON FUNCTION public.decide_permit(UUID, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.decide_permit(UUID, TEXT, TEXT) TO authenticated;

-- ---------- Badges ----------

ALTER TABLE badges
  ADD COLUMN IF NOT EXISTS issued_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS issued_by UUID REFERENCES auth.users(id);

-- ---------- Access rules: login required, contractors see only their own company ----------

ALTER TABLE profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE permit_approvals ENABLE ROW LEVEL SECURITY;

DO $$
DECLARE r RECORD;
BEGIN
  FOR r IN
    SELECT policyname, tablename FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename IN ('profiles', 'contractors', 'permits', 'permit_approvals', 'badges', 'courses',
                        'exam_results', 'alerts', 'findings', 'monthly_reports', 'recommendations')
  LOOP
    EXECUTE format('DROP POLICY %I ON public.%I', r.policyname, r.tablename);
  END LOOP;
END $$;

REVOKE ALL ON profiles, contractors, permits, permit_approvals, badges, courses, exam_results, alerts, findings, monthly_reports, recommendations FROM anon;
GRANT SELECT ON profiles, contractors, permits, permit_approvals, badges, courses, exam_results, alerts, findings, monthly_reports, recommendations TO authenticated;
GRANT INSERT, UPDATE ON contractors TO authenticated;
GRANT INSERT ON permits TO authenticated;
GRANT UPDATE ON badges TO authenticated;
GRANT USAGE ON SEQUENCE permit_no_seq TO authenticated;

CREATE POLICY profiles_select ON profiles FOR SELECT TO authenticated
  USING (id = auth.uid() OR my_role() IN ('safety', 'area_owner', 'manager'));

CREATE POLICY contractors_select ON contractors FOR SELECT TO authenticated
  USING (my_role() IN ('safety', 'area_owner', 'manager') OR id = my_contractor_id());
CREATE POLICY contractors_insert ON contractors FOR INSERT TO authenticated
  WITH CHECK (my_role() = 'safety');
CREATE POLICY contractors_update ON contractors FOR UPDATE TO authenticated
  USING (my_role() = 'safety') WITH CHECK (my_role() = 'safety');

CREATE POLICY permits_select ON permits FOR SELECT TO authenticated
  USING (my_role() IN ('safety', 'area_owner', 'manager') OR contractor_id = my_contractor_id());
CREATE POLICY permits_insert ON permits FOR INSERT TO authenticated
  WITH CHECK (
    status = 'pending' AND created_by = auth.uid()
    AND (my_role() = 'safety' OR (my_role() = 'contractor' AND contractor_id = my_contractor_id()))
  );

CREATE POLICY permit_approvals_select ON permit_approvals FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM permits p WHERE p.id = permit_id));

CREATE POLICY badges_select ON badges FOR SELECT TO authenticated
  USING (my_role() IN ('safety', 'area_owner', 'manager') OR company = my_company());
CREATE POLICY badges_update ON badges FOR UPDATE TO authenticated
  USING (my_role() = 'safety') WITH CHECK (my_role() = 'safety');

CREATE POLICY courses_select ON courses FOR SELECT TO authenticated
  USING (my_role() IS NOT NULL);

CREATE POLICY exam_results_select ON exam_results FOR SELECT TO authenticated
  USING (my_role() IN ('safety', 'area_owner', 'manager') OR company = my_company());

CREATE POLICY findings_select ON findings FOR SELECT TO authenticated
  USING (my_role() IN ('safety', 'area_owner', 'manager') OR contractor_id = my_contractor_id());

CREATE POLICY alerts_select ON alerts FOR SELECT TO authenticated
  USING (my_role() IN ('safety', 'area_owner', 'manager'));

CREATE POLICY monthly_reports_select ON monthly_reports FOR SELECT TO authenticated
  USING (my_role() IN ('safety', 'area_owner', 'manager'));

CREATE POLICY recommendations_select ON recommendations FOR SELECT TO authenticated
  USING (my_role() IN ('safety', 'area_owner', 'manager'));

-- ---------- Adding users ----------
-- 1) Supabase → Authentication → Users → Add user → Create new user (tick "Auto Confirm User")
-- 2) Give that login a role by running one of these, with the real email and name:
--
-- INSERT INTO profiles (id, full_name, role) SELECT id, 'สมชาย อารักษ์', 'safety' FROM auth.users WHERE email = 'safety@example.com';
-- INSERT INTO profiles (id, full_name, role) SELECT id, 'นายประสิทธิ์ มั่นคง', 'area_owner' FROM auth.users WHERE email = 'area@example.com';
-- INSERT INTO profiles (id, full_name, role) SELECT id, 'นายวีระพงษ์ เจริญสุข', 'manager' FROM auth.users WHERE email = 'manager@example.com';
-- INSERT INTO profiles (id, full_name, role, contractor_id)
--   SELECT u.id, 'นายอนุชา ศรีสมบัติ', 'contractor', c.id FROM auth.users u, contractors c
--   WHERE u.email = 'contractor@example.com' AND c.code = 'CTR-0203';


-- ===== SUPABASE_PHASE4_STATUS.sql
-- Phase 4: permit status after approval (start / suspend / resume / close) with history. Safe to re-run.

-- Lets the app show who approved (PostgREST can embed profiles through this key).
ALTER TABLE permit_approvals DROP CONSTRAINT IF EXISTS permit_approvals_decided_by_profile_fkey;
ALTER TABLE permit_approvals ADD CONSTRAINT permit_approvals_decided_by_profile_fkey
  FOREIGN KEY (decided_by) REFERENCES profiles(id);

CREATE TABLE IF NOT EXISTS permit_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  permit_id UUID NOT NULL REFERENCES permits(id) ON DELETE CASCADE,
  action TEXT NOT NULL CHECK (action IN ('start', 'suspend', 'resume', 'close')),
  from_status TEXT NOT NULL,
  to_status TEXT NOT NULL,
  note TEXT,
  acted_by UUID NOT NULL REFERENCES profiles(id),
  acted_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE permit_events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS permit_events_select ON permit_events;
CREATE POLICY permit_events_select ON permit_events FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM permits p WHERE p.id = permit_id));
REVOKE ALL ON permit_events FROM anon;
GRANT SELECT ON permit_events TO authenticated;

-- approved → active (start) → suspended (suspend, reason required) → active (resume); active/suspended → closed (close)
CREATE OR REPLACE FUNCTION public.change_permit_status(p_permit_id UUID, p_action TEXT, p_note TEXT DEFAULT NULL)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_from TEXT;
  v_to TEXT;
BEGIN
  IF my_role() IS NULL OR my_role() NOT IN ('safety', 'area_owner') THEN
    RAISE EXCEPTION 'เฉพาะ จป. และเจ้าของพื้นที่เท่านั้นที่เปลี่ยนสถานะงานได้';
  END IF;

  SELECT status INTO v_from FROM permits WHERE id = p_permit_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบ Permit';
  END IF;

  v_to := CASE
    WHEN p_action = 'start' AND v_from = 'approved' THEN 'active'
    WHEN p_action = 'suspend' AND v_from = 'active' THEN 'suspended'
    WHEN p_action = 'resume' AND v_from = 'suspended' THEN 'active'
    WHEN p_action = 'close' AND v_from IN ('active', 'suspended') THEN 'closed'
  END;
  IF v_to IS NULL THEN
    RAISE EXCEPTION 'Permit สถานะ % ใช้คำสั่งนี้ไม่ได้', v_from;
  END IF;
  IF p_action = 'suspend' AND coalesce(trim(p_note), '') = '' THEN
    RAISE EXCEPTION 'กรุณาระบุเหตุผลที่ระงับงาน';
  END IF;

  UPDATE permits SET status = v_to WHERE id = p_permit_id;
  INSERT INTO permit_events (permit_id, action, from_status, to_status, note, acted_by)
  VALUES (p_permit_id, p_action, v_from, v_to, nullif(trim(p_note), ''), auth.uid());

  RETURN v_to;
END
$$;

REVOKE ALL ON FUNCTION public.change_permit_status(UUID, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.change_permit_status(UUID, TEXT, TEXT) TO authenticated;


-- ===== SUPABASE_PHASE5_BADGES.sql
-- Phase 5: badge requests from the app and contractor editing. Safe to re-run.

-- ---------- Badge requests ----------

CREATE SEQUENCE IF NOT EXISTS badge_card_seq;

ALTER TABLE badges ADD COLUMN IF NOT EXISTS requested_by UUID DEFAULT auth.uid() REFERENCES auth.users(id);

ALTER TABLE badges ALTER COLUMN card_no SET DEFAULT
  'CT-' || (EXTRACT(YEAR FROM now() AT TIME ZONE 'Asia/Bangkok')::int + 543)
  || '-' || lpad(nextval('badge_card_seq')::text, 4, '0');
ALTER TABLE badges ALTER COLUMN training SET DEFAULT 'รอตรวจสอบ';
ALTER TABLE badges ALTER COLUMN training_status SET DEFAULT 'warn';
ALTER TABLE badges ALTER COLUMN status SET DEFAULT 'pending_docs';

GRANT INSERT ON badges TO authenticated;
GRANT USAGE ON SEQUENCE badge_card_seq TO authenticated;

-- Contractors may only request badges for their own company, starting at "รอเอกสาร" with training unverified.
DROP POLICY IF EXISTS badges_insert ON badges;
CREATE POLICY badges_insert ON badges FOR INSERT TO authenticated
  WITH CHECK (
    requested_by = auth.uid() AND issued_at IS NULL AND (
      (my_role() = 'safety' AND status <> 'issued')
      OR (my_role() = 'contractor' AND company = my_company() AND status = 'pending_docs' AND training_status = 'warn')
    )
  );

-- ---------- Contractors ----------

-- Badges and exam results refer to the company by name, so names must be unique and renames must follow through.
CREATE UNIQUE INDEX IF NOT EXISTS contractors_name_key ON contractors (name);

CREATE OR REPLACE FUNCTION public.sync_contractor_name() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF NEW.name IS DISTINCT FROM OLD.name THEN
    UPDATE badges SET company = NEW.name WHERE company = OLD.name;
    UPDATE exam_results SET company = NEW.name WHERE company = OLD.name;
  END IF;
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS contractors_sync_name ON contractors;
CREATE TRIGGER contractors_sync_name AFTER UPDATE OF name ON contractors
  FOR EACH ROW EXECUTE FUNCTION public.sync_contractor_name();


-- ===== SUPABASE_PHASE6_TRAINING.sql
-- Phase 6: courses with YouTube videos, question banks and online exams graded in the database. Safe to re-run.

-- ---------- Courses ----------

ALTER TABLE courses
  ADD COLUMN IF NOT EXISTS video_url TEXT,
  ADD COLUMN IF NOT EXISTS pass_score INTEGER NOT NULL DEFAULT 80 CHECK (pass_score BETWEEN 1 AND 100),
  ADD COLUMN IF NOT EXISTS question_count INTEGER NOT NULL DEFAULT 10 CHECK (question_count BETWEEN 1 AND 100),
  ADD COLUMN IF NOT EXISTS active BOOLEAN NOT NULL DEFAULT true;

-- Only TR-101 starts as mandatory for everyone; later runs leave the safety officer's choices alone.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'courses' AND column_name = 'required') THEN
    ALTER TABLE courses ADD COLUMN required BOOLEAN NOT NULL DEFAULT false;
    UPDATE courses SET required = true WHERE code = 'TR-101';
  END IF;
END $$;

DROP POLICY IF EXISTS courses_insert ON courses;
DROP POLICY IF EXISTS courses_update ON courses;
CREATE POLICY courses_insert ON courses FOR INSERT TO authenticated WITH CHECK (my_role() = 'safety');
CREATE POLICY courses_update ON courses FOR UPDATE TO authenticated USING (my_role() = 'safety') WITH CHECK (my_role() = 'safety');
GRANT INSERT, UPDATE ON courses TO authenticated;

-- ---------- Question bank (answers visible to safety officers only) ----------

CREATE TABLE IF NOT EXISTS course_questions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  course_code TEXT NOT NULL REFERENCES courses(code) ON DELETE CASCADE,
  question TEXT NOT NULL,
  options TEXT[] NOT NULL,
  correct_index INTEGER NOT NULL,
  sort INTEGER NOT NULL DEFAULT 0,
  CONSTRAINT course_questions_valid CHECK (
    cardinality(options) BETWEEN 2 AND 6 AND correct_index >= 0 AND correct_index < cardinality(options)
  )
);

ALTER TABLE course_questions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS course_questions_safety ON course_questions;
CREATE POLICY course_questions_safety ON course_questions FOR ALL TO authenticated
  USING (my_role() = 'safety') WITH CHECK (my_role() = 'safety');
REVOKE ALL ON course_questions FROM anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON course_questions TO authenticated;

-- ---------- Exam attempts (reached only through the functions below) ----------

CREATE TABLE IF NOT EXISTS exam_attempts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  course_code TEXT NOT NULL REFERENCES courses(code) ON DELETE CASCADE,
  badge_id UUID NOT NULL REFERENCES badges(id) ON DELETE CASCADE,
  question_ids UUID[] NOT NULL,
  started_by UUID NOT NULL REFERENCES auth.users(id),
  started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  submitted_at TIMESTAMPTZ,
  score INTEGER
);
ALTER TABLE exam_attempts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON exam_attempts FROM anon, authenticated;

ALTER TABLE exam_results ADD COLUMN IF NOT EXISTS badge_id UUID REFERENCES badges(id) ON DELETE SET NULL;

-- Draws random questions and returns them without the correct answers.
CREATE OR REPLACE FUNCTION public.start_exam(p_course_code TEXT, p_badge_id UUID)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_course courses;
  v_badge badges;
  v_ids UUID[];
  v_attempt UUID;
BEGIN
  SELECT * INTO v_course FROM courses WHERE code = p_course_code AND active;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบหลักสูตร หรือหลักสูตรนี้ปิดใช้งาน';
  END IF;

  SELECT * INTO v_badge FROM badges WHERE id = p_badge_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบผู้เข้าอบรม';
  END IF;
  IF NOT (my_role() = 'safety' OR (my_role() = 'contractor' AND v_badge.company = my_company())) THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์จัดสอบให้ผู้เข้าอบรมคนนี้';
  END IF;

  SELECT array_agg(id) INTO v_ids FROM (
    SELECT id FROM course_questions WHERE course_code = p_course_code ORDER BY random() LIMIT v_course.question_count
  ) q;
  IF v_ids IS NULL THEN
    RAISE EXCEPTION 'หลักสูตรนี้ยังไม่มีข้อสอบ';
  END IF;

  INSERT INTO exam_attempts (course_code, badge_id, question_ids, started_by)
  VALUES (p_course_code, p_badge_id, v_ids, auth.uid())
  RETURNING id INTO v_attempt;

  RETURN jsonb_build_object(
    'attempt_id', v_attempt,
    'questions', (
      SELECT jsonb_agg(jsonb_build_object('id', q.id, 'question', q.question, 'options', q.options) ORDER BY array_position(v_ids, q.id))
      FROM course_questions q WHERE q.id = ANY (v_ids)
    )
  );
END
$$;

-- Grades every drawn question (unanswered counts as wrong), records the result and refreshes the badge's training status.
CREATE OR REPLACE FUNCTION public.submit_exam(p_attempt_id UUID, p_answers JSONB)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_attempt exam_attempts;
  v_course courses;
  v_badge badges;
  v_total INTEGER;
  v_correct INTEGER;
  v_score INTEGER;
  v_passed BOOLEAN;
  v_required INTEGER;
  v_passed_required INTEGER;
BEGIN
  SELECT * INTO v_attempt FROM exam_attempts WHERE id = p_attempt_id FOR UPDATE;
  IF NOT FOUND OR v_attempt.started_by <> auth.uid() THEN
    RAISE EXCEPTION 'ไม่พบการสอบนี้';
  END IF;
  IF v_attempt.submitted_at IS NOT NULL THEN
    RAISE EXCEPTION 'ส่งคำตอบของการสอบนี้ไปแล้ว';
  END IF;

  SELECT * INTO v_course FROM courses WHERE code = v_attempt.course_code;
  SELECT * INTO v_badge FROM badges WHERE id = v_attempt.badge_id;

  v_total := cardinality(v_attempt.question_ids);
  SELECT count(*) INTO v_correct
  FROM course_questions q
  WHERE q.id = ANY (v_attempt.question_ids)
    AND jsonb_typeof(p_answers -> q.id::text) = 'number'
    AND (p_answers ->> q.id::text)::int = q.correct_index;

  v_score := round(100.0 * v_correct / v_total);
  v_passed := v_score >= v_course.pass_score;

  UPDATE exam_attempts SET submitted_at = now(), score = v_score WHERE id = p_attempt_id;

  INSERT INTO exam_results (name, company, course_code, taken_on, score, result, badge_id)
  VALUES (v_badge.name, v_badge.company, v_course.code, (now() AT TIME ZONE 'Asia/Bangkok')::date, v_score,
          CASE WHEN v_passed THEN 'pass' ELSE 'fail' END, v_badge.id);

  SELECT count(*) INTO v_required FROM courses WHERE required AND active;
  SELECT count(DISTINCT r.course_code) INTO v_passed_required
  FROM exam_results r JOIN courses c ON c.code = r.course_code
  WHERE r.badge_id = v_badge.id AND r.result = 'pass' AND c.required AND c.active;

  IF v_required > 0 THEN
    UPDATE badges SET
      training = 'ผ่าน ' || v_passed_required || '/' || v_required,
      training_status = CASE WHEN v_passed_required >= v_required THEN 'ok' ELSE 'warn' END,
      status = CASE WHEN status = 'pending_training' AND v_passed_required >= v_required THEN 'ready' ELSE status END
    WHERE id = v_badge.id;
  END IF;

  RETURN jsonb_build_object('score', v_score, 'passed', v_passed, 'correct', v_correct, 'total', v_total, 'pass_score', v_course.pass_score);
END
$$;

REVOKE ALL ON FUNCTION public.start_exam(TEXT, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.submit_exam(UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_exam(TEXT, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.submit_exam(UUID, JSONB) TO authenticated;


-- ===== SUPABASE_PHASE7_COURSE_DELETE.sql
-- Phase 7: let safety officers delete courses. Safe to re-run.
-- A course that already has exam results cannot be deleted (exam_results keeps its foreign key), so history is never lost;
-- deleting removes the course's questions and unfinished attempts with it.

DROP POLICY IF EXISTS courses_delete ON courses;
CREATE POLICY courses_delete ON courses FOR DELETE TO authenticated USING (my_role() = 'safety');
GRANT DELETE ON courses TO authenticated;


-- ===== SUPABASE_PHASE8_USERS.sql
-- Phase 8: user and role management for safety officers. Safe to re-run.

-- The admin-users Edge Function uses service_role, which bypasses RLS but still needs table privileges;
-- this project was created without Supabase's default grants.
GRANT ALL ON ALL TABLES IN SCHEMA public TO service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO service_role;

-- Revoking access deactivates the profile instead of deleting it, so approval and status history keep their author.
ALTER TABLE profiles ADD COLUMN IF NOT EXISTS active BOOLEAN NOT NULL DEFAULT true;

CREATE OR REPLACE FUNCTION public.my_role() RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT role FROM profiles WHERE id = auth.uid() AND active $$;

CREATE OR REPLACE FUNCTION public.my_contractor_id() RETURNS UUID
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT contractor_id FROM profiles WHERE id = auth.uid() AND active $$;

CREATE OR REPLACE FUNCTION public.my_company() RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT c.name FROM profiles p JOIN contractors c ON c.id = p.contractor_id WHERE p.id = auth.uid() AND p.active $$;

-- Every login with its role; returns nothing unless the caller is a safety officer.
CREATE OR REPLACE FUNCTION public.admin_list_users()
RETURNS TABLE (
  id UUID, email TEXT, full_name TEXT, role TEXT, active BOOLEAN,
  contractor_id UUID, contractor_name TEXT, created_at TIMESTAMPTZ, last_sign_in_at TIMESTAMPTZ
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT u.id, u.email::text, p.full_name, p.role, p.active, p.contractor_id, c.name, u.created_at, u.last_sign_in_at
  FROM auth.users u
  LEFT JOIN profiles p ON p.id = u.id
  LEFT JOIN contractors c ON c.id = p.contractor_id
  WHERE my_role() = 'safety'
  ORDER BY u.created_at
$$;

-- p_role NULL revokes access. A safety officer cannot change their own role, so the system always keeps an admin.
CREATE OR REPLACE FUNCTION public.admin_set_profile(p_user_id UUID, p_full_name TEXT, p_role TEXT, p_contractor_id UUID DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF my_role() IS DISTINCT FROM 'safety' THEN
    RAISE EXCEPTION 'เฉพาะ จป. เท่านั้นที่กำหนดสิทธิ์ผู้ใช้ได้';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id = p_user_id) THEN
    RAISE EXCEPTION 'ไม่พบบัญชีผู้ใช้';
  END IF;
  IF p_user_id = auth.uid() AND p_role IS DISTINCT FROM 'safety' THEN
    RAISE EXCEPTION 'เปลี่ยนหรือยกเลิกสิทธิ์ของตัวเองไม่ได้';
  END IF;

  IF p_role IS NULL THEN
    UPDATE profiles SET active = false WHERE id = p_user_id;
    RETURN;
  END IF;

  IF p_role NOT IN ('safety', 'contractor', 'area_owner', 'manager') THEN
    RAISE EXCEPTION 'บทบาทไม่ถูกต้อง';
  END IF;
  IF p_role = 'contractor' AND p_contractor_id IS NULL THEN
    RAISE EXCEPTION 'บัญชีผู้รับเหมาต้องเลือกบริษัท';
  END IF;
  IF coalesce(trim(p_full_name), '') = '' THEN
    RAISE EXCEPTION 'กรุณาใส่ชื่อที่แสดง';
  END IF;

  INSERT INTO profiles (id, full_name, role, contractor_id, active)
  VALUES (p_user_id, trim(p_full_name), p_role, CASE WHEN p_role = 'contractor' THEN p_contractor_id END, true)
  ON CONFLICT (id) DO UPDATE
    SET full_name = EXCLUDED.full_name, role = EXCLUDED.role, contractor_id = EXCLUDED.contractor_id, active = true;
END
$$;

REVOKE ALL ON FUNCTION public.admin_list_users() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_set_profile(UUID, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_list_users() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_set_profile(UUID, TEXT, TEXT, UUID) TO authenticated;


-- ===== SUPABASE_PHASE9_PASSWORD.sql
-- Phase 9: force a password change after a safety officer creates an account or resets its password. Safe to re-run.

ALTER TABLE profiles ADD COLUMN IF NOT EXISTS must_change_password BOOLEAN NOT NULL DEFAULT false;

CREATE OR REPLACE FUNCTION public.admin_require_password_change(p_user_id UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF my_role() IS DISTINCT FROM 'safety' THEN
    RAISE EXCEPTION 'เฉพาะ จป. เท่านั้น';
  END IF;
  UPDATE profiles SET must_change_password = true WHERE id = p_user_id;
END
$$;

-- Called by the user after setting their own password.
CREATE OR REPLACE FUNCTION public.password_changed() RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$ UPDATE profiles SET must_change_password = false WHERE id = auth.uid() $$;

REVOKE ALL ON FUNCTION public.admin_require_password_change(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.password_changed() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_require_password_change(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.password_changed() TO authenticated;


-- ===== SUPABASE_PHASE10_FINDINGS.sql
-- Phase 10: record site-inspection findings in the app and close them out. Safe to re-run.

ALTER TABLE findings
  ADD COLUMN IF NOT EXISTS permit_id UUID REFERENCES permits(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS area TEXT,
  ADD COLUMN IF NOT EXISTS detail TEXT,
  ADD COLUMN IF NOT EXISTS severity TEXT NOT NULL DEFAULT 'ปานกลาง' CHECK (severity IN ('สูง', 'ปานกลาง', 'ต่ำ')),
  ADD COLUMN IF NOT EXISTS due_on DATE,
  ADD COLUMN IF NOT EXISTS reported_by UUID DEFAULT auth.uid() REFERENCES profiles(id),
  ADD COLUMN IF NOT EXISTS resolved_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS resolved_by UUID REFERENCES profiles(id),
  ADD COLUMN IF NOT EXISTS resolution_note TEXT,
  ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ NOT NULL DEFAULT now();

GRANT INSERT, DELETE ON findings TO authenticated;

DROP POLICY IF EXISTS findings_insert ON findings;
CREATE POLICY findings_insert ON findings FOR INSERT TO authenticated
  WITH CHECK (my_role() IN ('safety', 'area_owner') AND reported_by = auth.uid() AND NOT resolved);

-- For entries recorded by mistake; closing a real finding goes through resolve_finding instead.
DROP POLICY IF EXISTS findings_delete ON findings;
CREATE POLICY findings_delete ON findings FOR DELETE TO authenticated
  USING (my_role() = 'safety');

CREATE OR REPLACE FUNCTION public.resolve_finding(p_finding_id UUID, p_note TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF my_role() IS NULL OR my_role() NOT IN ('safety', 'area_owner') THEN
    RAISE EXCEPTION 'เฉพาะ จป. และเจ้าของพื้นที่เท่านั้นที่ปิดข้อบกพร่องได้';
  END IF;
  IF coalesce(trim(p_note), '') = '' THEN
    RAISE EXCEPTION 'กรุณาระบุการแก้ไขที่ทำ';
  END IF;

  UPDATE findings
  SET resolved = true, resolved_at = now(), resolved_by = auth.uid(), resolution_note = trim(p_note)
  WHERE id = p_finding_id AND NOT resolved;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบข้อบกพร่อง หรือปิดไปแล้ว';
  END IF;
END
$$;

REVOKE ALL ON FUNCTION public.resolve_finding(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.resolve_finding(UUID, TEXT) TO authenticated;


-- ===== SUPABASE_PHASE11_ATTACHMENTS.sql
-- Phase 11: permit file attachments stored in Supabase Storage. Safe to re-run.

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('permit-files', 'permit-files', false, 10485760, ARRAY['application/pdf', 'image/jpeg', 'image/png'])
ON CONFLICT (id) DO UPDATE
  SET public = false, file_size_limit = EXCLUDED.file_size_limit, allowed_mime_types = EXCLUDED.allowed_mime_types;

CREATE TABLE IF NOT EXISTS permit_attachments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  permit_id UUID NOT NULL REFERENCES permits(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  file_path TEXT NOT NULL UNIQUE,
  file_name TEXT NOT NULL,
  size INTEGER NOT NULL,
  content_type TEXT,
  uploaded_by UUID NOT NULL DEFAULT auth.uid() REFERENCES profiles(id),
  uploaded_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE permit_attachments ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON permit_attachments FROM anon;
GRANT SELECT, INSERT, DELETE ON permit_attachments TO authenticated;
GRANT ALL ON permit_attachments TO service_role;

-- Take the storage folder name (text) so a malformed path is simply "not allowed" instead of a uuid cast error.
CREATE OR REPLACE FUNCTION public.can_view_permit(p_permit_id TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM permits p WHERE p.id::text = p_permit_id AND (
      my_role() IN ('safety', 'area_owner', 'manager')
      OR (my_role() = 'contractor' AND p.contractor_id = my_contractor_id())
    )
  )
$$;

CREATE OR REPLACE FUNCTION public.can_attach_to_permit(p_permit_id TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM permits p WHERE p.id::text = p_permit_id AND (
      my_role() IN ('safety', 'area_owner')
      OR (my_role() = 'contractor' AND p.contractor_id = my_contractor_id())
    )
  )
$$;

DROP POLICY IF EXISTS permit_attachments_select ON permit_attachments;
DROP POLICY IF EXISTS permit_attachments_insert ON permit_attachments;
DROP POLICY IF EXISTS permit_attachments_delete ON permit_attachments;
CREATE POLICY permit_attachments_select ON permit_attachments FOR SELECT TO authenticated
  USING (can_view_permit(permit_id::text));
CREATE POLICY permit_attachments_insert ON permit_attachments FOR INSERT TO authenticated
  WITH CHECK (uploaded_by = auth.uid() AND can_attach_to_permit(permit_id::text) AND split_part(file_path, '/', 1) = permit_id::text);
CREATE POLICY permit_attachments_delete ON permit_attachments FOR DELETE TO authenticated
  USING (uploaded_by = auth.uid() OR my_role() = 'safety');

-- Files live at permit-files/<permit id>/<random name>. The app removes the file before its row,
-- so the delete rule can look the uploader up in permit_attachments.
DROP POLICY IF EXISTS "permit files read" ON storage.objects;
DROP POLICY IF EXISTS "permit files upload" ON storage.objects;
DROP POLICY IF EXISTS "permit files delete" ON storage.objects;
CREATE POLICY "permit files read" ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'permit-files' AND public.can_view_permit((storage.foldername(name))[1]));
CREATE POLICY "permit files upload" ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'permit-files' AND public.can_attach_to_permit((storage.foldername(name))[1]));
CREATE POLICY "permit files delete" ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'permit-files' AND (
      public.my_role() = 'safety'
      OR EXISTS (SELECT 1 FROM public.permit_attachments a WHERE a.file_path = storage.objects.name AND a.uploaded_by = auth.uid())
    )
  );


-- ===== SUPABASE_PHASE12_BADGE_PHOTO_QR.sql
-- Phase 12: worker photos on badges and QR verification. Safe to re-run.

ALTER TABLE badges
  ADD COLUMN IF NOT EXISTS photo_path TEXT,
  ADD COLUMN IF NOT EXISTS verify_token UUID NOT NULL DEFAULT gen_random_uuid();
CREATE UNIQUE INDEX IF NOT EXISTS badges_verify_token_key ON badges (verify_token);

-- ---------- Photos (private bucket, files at badge-photos/<badge id>/<random>.jpg) ----------

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('badge-photos', 'badge-photos', false, 2097152, ARRAY['image/jpeg', 'image/png'])
ON CONFLICT (id) DO UPDATE
  SET public = false, file_size_limit = EXCLUDED.file_size_limit, allowed_mime_types = EXCLUDED.allowed_mime_types;

CREATE OR REPLACE FUNCTION public.can_view_badge(p_badge_id TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM badges b WHERE b.id::text = p_badge_id AND (
      my_role() IN ('safety', 'area_owner', 'manager')
      OR (my_role() = 'contractor' AND b.company = my_company())
    )
  )
$$;

CREATE OR REPLACE FUNCTION public.can_edit_badge_photo(p_badge_id TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM badges b WHERE b.id::text = p_badge_id AND (
      my_role() = 'safety'
      OR (my_role() = 'contractor' AND b.company = my_company())
    )
  )
$$;

DROP POLICY IF EXISTS "badge photos read" ON storage.objects;
DROP POLICY IF EXISTS "badge photos upload" ON storage.objects;
DROP POLICY IF EXISTS "badge photos delete" ON storage.objects;
CREATE POLICY "badge photos read" ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'badge-photos' AND public.can_view_badge((storage.foldername(name))[1]));
CREATE POLICY "badge photos upload" ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'badge-photos' AND public.can_edit_badge_photo((storage.foldername(name))[1]));
CREATE POLICY "badge photos delete" ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'badge-photos' AND public.can_edit_badge_photo((storage.foldername(name))[1]));

-- Contractors cannot update badges directly, so the photo is attached through this check. Returns the previous path.
CREATE OR REPLACE FUNCTION public.set_badge_photo(p_badge_id UUID, p_path TEXT) RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_old TEXT;
BEGIN
  IF NOT can_edit_badge_photo(p_badge_id::text) THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์เปลี่ยนรูปของบัตรนี้';
  END IF;
  IF split_part(p_path, '/', 1) <> p_badge_id::text THEN
    RAISE EXCEPTION 'ที่อยู่ไฟล์รูปไม่ถูกต้อง';
  END IF;
  SELECT photo_path INTO v_old FROM badges WHERE id = p_badge_id;
  UPDATE badges SET photo_path = p_path WHERE id = p_badge_id;
  RETURN v_old;
END
$$;

REVOKE ALL ON FUNCTION public.set_badge_photo(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_badge_photo(UUID, TEXT) TO authenticated;

-- ---------- QR verification (public: scanned by gate guards without logging in) ----------
-- Returns only what is printed on the card plus its current status; never the ID number or photo.
CREATE OR REPLACE FUNCTION public.verify_badge(p_token UUID) RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'name', b.name, 'company', b.company, 'card_no', b.card_no, 'tier', b.tier, 'kind', b.kind, 'role', b.role,
    'expiry', b.expiry, 'status', b.status, 'training', b.training, 'training_status', b.training_status,
    'perms', b.perms, 'contractor_status', c.status
  )
  FROM badges b LEFT JOIN contractors c ON c.name = b.company
  WHERE b.verify_token = p_token
$$;

REVOKE ALL ON FUNCTION public.verify_badge(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.verify_badge(UUID) TO anon, authenticated;


-- ===== SUPABASE_PHASE13_ALERTS_REPORTS.sql
-- Phase 13: manage dashboard alerts, monthly report figures and management recommendations in the app. Safe to re-run.

-- ---------- Alerts (safety officers and area owners) ----------

ALTER TABLE alerts
  ADD COLUMN IF NOT EXISTS created_by UUID DEFAULT auth.uid() REFERENCES profiles(id),
  ADD COLUMN IF NOT EXISTS closed_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS closed_by UUID REFERENCES profiles(id);

GRANT INSERT, UPDATE ON alerts TO authenticated;

DROP POLICY IF EXISTS alerts_insert ON alerts;
DROP POLICY IF EXISTS alerts_update ON alerts;
CREATE POLICY alerts_insert ON alerts FOR INSERT TO authenticated
  WITH CHECK (my_role() IN ('safety', 'area_owner') AND created_by = auth.uid() AND closed_at IS NULL AND severity IN ('bad', 'warn', 'info'));
CREATE POLICY alerts_update ON alerts FOR UPDATE TO authenticated
  USING (my_role() IN ('safety', 'area_owner'))
  WITH CHECK (my_role() IN ('safety', 'area_owner') AND severity IN ('bad', 'warn', 'info'));

-- ---------- Monthly report figures (safety officers) ----------

GRANT INSERT, UPDATE ON monthly_reports TO authenticated;

DROP POLICY IF EXISTS monthly_reports_insert ON monthly_reports;
DROP POLICY IF EXISTS monthly_reports_update ON monthly_reports;
CREATE POLICY monthly_reports_insert ON monthly_reports FOR INSERT TO authenticated
  WITH CHECK (my_role() = 'safety' AND extract(day FROM month) = 1);
CREATE POLICY monthly_reports_update ON monthly_reports FOR UPDATE TO authenticated
  USING (my_role() = 'safety') WITH CHECK (my_role() = 'safety' AND extract(day FROM month) = 1);

-- ---------- Management recommendations (safety officers) ----------

GRANT INSERT, UPDATE, DELETE ON recommendations TO authenticated;

DROP POLICY IF EXISTS recommendations_insert ON recommendations;
DROP POLICY IF EXISTS recommendations_update ON recommendations;
DROP POLICY IF EXISTS recommendations_delete ON recommendations;
CREATE POLICY recommendations_insert ON recommendations FOR INSERT TO authenticated
  WITH CHECK (my_role() = 'safety' AND priority IN ('high', 'medium', 'low'));
CREATE POLICY recommendations_update ON recommendations FOR UPDATE TO authenticated
  USING (my_role() = 'safety') WITH CHECK (my_role() = 'safety' AND priority IN ('high', 'medium', 'low'));
CREATE POLICY recommendations_delete ON recommendations FOR DELETE TO authenticated
  USING (my_role() = 'safety');


-- ===== SUPABASE_PHASE14_PERMISSIONS.sql
-- Phase 14: per-user permissions on top of roles. Safe to re-run.
-- Every write rule now asks can('<permission>') instead of checking the role directly.
-- can() = the user's override if there is one, otherwise the default for their role.

CREATE TABLE IF NOT EXISTS role_permissions (
  role TEXT NOT NULL,
  permission TEXT NOT NULL,
  allowed BOOLEAN NOT NULL,
  PRIMARY KEY (role, permission)
);

CREATE TABLE IF NOT EXISTS user_permissions (
  user_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  permission TEXT NOT NULL,
  allowed BOOLEAN NOT NULL,
  set_by UUID REFERENCES profiles(id) DEFAULT auth.uid(),
  set_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, permission)
);

ALTER TABLE role_permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE user_permissions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON role_permissions, user_permissions FROM anon, authenticated;

-- Role defaults; ON CONFLICT DO NOTHING so later edits to a default are not overwritten by re-running.
INSERT INTO role_permissions (role, permission, allowed)
SELECT r.role, p.permission,
  CASE r.role
    WHEN 'safety' THEN true
    WHEN 'area_owner' THEN p.permission IN ('approve_permits', 'manage_permit_status', 'manage_findings', 'manage_alerts', 'view_reports')
    WHEN 'manager' THEN p.permission IN ('approve_permits', 'view_reports')
    WHEN 'contractor' THEN p.permission IN ('manage_badges', 'run_exams', 'request_permits')
  END
FROM (VALUES ('safety'), ('area_owner'), ('manager'), ('contractor')) AS r(role)
CROSS JOIN (VALUES
  ('manage_contractors'), ('manage_badges'), ('manage_courses'), ('run_exams'), ('request_permits'), ('approve_permits'),
  ('manage_permit_status'), ('manage_findings'), ('manage_alerts'), ('manage_reports_data'), ('view_reports'), ('manage_users')
) AS p(permission)
ON CONFLICT (role, permission) DO NOTHING;

CREATE OR REPLACE FUNCTION public.can(p_permission TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT COALESCE(
    (SELECT up.allowed FROM user_permissions up WHERE up.user_id = auth.uid() AND up.permission = p_permission),
    (SELECT rp.allowed FROM role_permissions rp WHERE rp.role = my_role() AND rp.permission = p_permission),
    false
  )
$$;

/** Permissions the signed-in user actually has, for showing or hiding parts of the app. */
CREATE OR REPLACE FUNCTION public.my_permissions() RETURNS TEXT[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT COALESCE(array_agg(p.permission ORDER BY p.permission), '{}')
  FROM (SELECT DISTINCT permission FROM role_permissions) p
  WHERE can(p.permission)
$$;

CREATE OR REPLACE FUNCTION public.admin_list_permissions(p_user_id UUID)
RETURNS TABLE (permission TEXT, role_default BOOLEAN, override BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT p.permission,
    COALESCE((SELECT rp.allowed FROM role_permissions rp JOIN profiles pr ON pr.id = p_user_id AND rp.role = pr.role AND rp.permission = p.permission), false),
    (SELECT up.allowed FROM user_permissions up WHERE up.user_id = p_user_id AND up.permission = p.permission)
  FROM (SELECT DISTINCT permission FROM role_permissions) p
  WHERE can('manage_users')
  ORDER BY p.permission
$$;

/** p_allowed NULL removes the override so the role default applies again. */
CREATE OR REPLACE FUNCTION public.admin_set_permission(p_user_id UUID, p_permission TEXT, p_allowed BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF NOT can('manage_users') THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์กำหนดสิทธิ์ผู้ใช้';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM role_permissions WHERE permission = p_permission) THEN
    RAISE EXCEPTION 'ไม่รู้จักสิทธิ์นี้';
  END IF;
  IF p_user_id = auth.uid() AND p_permission = 'manage_users' AND p_allowed IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'ปิดสิทธิ์จัดการผู้ใช้ของตัวเองไม่ได้';
  END IF;

  IF p_allowed IS NULL THEN
    DELETE FROM user_permissions WHERE user_id = p_user_id AND permission = p_permission;
  ELSE
    INSERT INTO user_permissions (user_id, permission, allowed, set_by, set_at)
    VALUES (p_user_id, p_permission, p_allowed, auth.uid(), now())
    ON CONFLICT (user_id, permission) DO UPDATE SET allowed = EXCLUDED.allowed, set_by = EXCLUDED.set_by, set_at = EXCLUDED.set_at;
  END IF;
END
$$;

REVOKE ALL ON FUNCTION public.can(TEXT), public.my_permissions(), public.admin_list_permissions(UUID), public.admin_set_permission(UUID, TEXT, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can(TEXT), public.my_permissions(), public.admin_list_permissions(UUID), public.admin_set_permission(UUID, TEXT, BOOLEAN) TO authenticated;

-- ---------- Table rules ----------

DROP POLICY IF EXISTS contractors_insert ON contractors;
DROP POLICY IF EXISTS contractors_update ON contractors;
CREATE POLICY contractors_insert ON contractors FOR INSERT TO authenticated WITH CHECK (can('manage_contractors'));
CREATE POLICY contractors_update ON contractors FOR UPDATE TO authenticated
  USING (can('manage_contractors')) WITH CHECK (can('manage_contractors'));

DROP POLICY IF EXISTS badges_insert ON badges;
DROP POLICY IF EXISTS badges_update ON badges;
CREATE POLICY badges_insert ON badges FOR INSERT TO authenticated
  WITH CHECK (
    can('manage_badges') AND requested_by = auth.uid() AND issued_at IS NULL AND (
      (my_role() = 'contractor' AND company = my_company() AND status = 'pending_docs' AND training_status = 'warn')
      OR (my_role() <> 'contractor' AND status <> 'issued')
    )
  );
CREATE POLICY badges_update ON badges FOR UPDATE TO authenticated
  USING (can('manage_badges') AND my_role() <> 'contractor')
  WITH CHECK (can('manage_badges') AND my_role() <> 'contractor');

DROP POLICY IF EXISTS courses_insert ON courses;
DROP POLICY IF EXISTS courses_update ON courses;
DROP POLICY IF EXISTS courses_delete ON courses;
DROP POLICY IF EXISTS course_questions_safety ON course_questions;
CREATE POLICY courses_insert ON courses FOR INSERT TO authenticated WITH CHECK (can('manage_courses'));
CREATE POLICY courses_update ON courses FOR UPDATE TO authenticated USING (can('manage_courses')) WITH CHECK (can('manage_courses'));
CREATE POLICY courses_delete ON courses FOR DELETE TO authenticated USING (can('manage_courses'));
CREATE POLICY course_questions_manage ON course_questions FOR ALL TO authenticated
  USING (can('manage_courses')) WITH CHECK (can('manage_courses'));

DROP POLICY IF EXISTS permits_insert ON permits;
CREATE POLICY permits_insert ON permits FOR INSERT TO authenticated
  WITH CHECK (
    can('request_permits') AND status = 'pending' AND created_by = auth.uid()
    AND (my_role() <> 'contractor' OR contractor_id = my_contractor_id())
  );

DROP POLICY IF EXISTS findings_insert ON findings;
DROP POLICY IF EXISTS findings_delete ON findings;
CREATE POLICY findings_insert ON findings FOR INSERT TO authenticated
  WITH CHECK (can('manage_findings') AND reported_by = auth.uid() AND NOT resolved);
CREATE POLICY findings_delete ON findings FOR DELETE TO authenticated USING (can('manage_findings'));

DROP POLICY IF EXISTS alerts_insert ON alerts;
DROP POLICY IF EXISTS alerts_update ON alerts;
DROP POLICY IF EXISTS alerts_select ON alerts;
CREATE POLICY alerts_select ON alerts FOR SELECT TO authenticated
  USING (my_role() IN ('safety', 'area_owner', 'manager') OR can('manage_alerts'));
CREATE POLICY alerts_insert ON alerts FOR INSERT TO authenticated
  WITH CHECK (can('manage_alerts') AND created_by = auth.uid() AND closed_at IS NULL AND severity IN ('bad', 'warn', 'info'));
CREATE POLICY alerts_update ON alerts FOR UPDATE TO authenticated
  USING (can('manage_alerts')) WITH CHECK (can('manage_alerts') AND severity IN ('bad', 'warn', 'info'));

DROP POLICY IF EXISTS monthly_reports_select ON monthly_reports;
DROP POLICY IF EXISTS monthly_reports_insert ON monthly_reports;
DROP POLICY IF EXISTS monthly_reports_update ON monthly_reports;
CREATE POLICY monthly_reports_select ON monthly_reports FOR SELECT TO authenticated USING (can('view_reports'));
CREATE POLICY monthly_reports_insert ON monthly_reports FOR INSERT TO authenticated
  WITH CHECK (can('manage_reports_data') AND extract(day FROM month) = 1);
CREATE POLICY monthly_reports_update ON monthly_reports FOR UPDATE TO authenticated
  USING (can('manage_reports_data')) WITH CHECK (can('manage_reports_data') AND extract(day FROM month) = 1);

DROP POLICY IF EXISTS recommendations_select ON recommendations;
DROP POLICY IF EXISTS recommendations_insert ON recommendations;
DROP POLICY IF EXISTS recommendations_update ON recommendations;
DROP POLICY IF EXISTS recommendations_delete ON recommendations;
CREATE POLICY recommendations_select ON recommendations FOR SELECT TO authenticated USING (can('view_reports'));
CREATE POLICY recommendations_insert ON recommendations FOR INSERT TO authenticated
  WITH CHECK (can('manage_reports_data') AND priority IN ('high', 'medium', 'low'));
CREATE POLICY recommendations_update ON recommendations FOR UPDATE TO authenticated
  USING (can('manage_reports_data')) WITH CHECK (can('manage_reports_data') AND priority IN ('high', 'medium', 'low'));
CREATE POLICY recommendations_delete ON recommendations FOR DELETE TO authenticated USING (can('manage_reports_data'));

-- ---------- Functions that enforced roles ----------

CREATE OR REPLACE FUNCTION public.decide_permit(p_permit_id UUID, p_decision TEXT, p_note TEXT DEFAULT NULL)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_permit permits;
  v_step TEXT;
BEGIN
  IF p_decision NOT IN ('approved', 'rejected') THEN
    RAISE EXCEPTION 'ผลการพิจารณาไม่ถูกต้อง';
  END IF;
  IF NOT can('approve_permits') THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์อนุมัติ Permit';
  END IF;

  SELECT * INTO v_permit FROM permits WHERE id = p_permit_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบ Permit';
  END IF;

  v_step := permit_next_step(v_permit);
  IF v_step IS NULL THEN
    RAISE EXCEPTION 'Permit นี้ไม่ได้อยู่ในขั้นตอนรออนุมัติ';
  END IF;
  IF my_role() IS DISTINCT FROM v_step THEN
    RAISE EXCEPTION 'บทบาทของคุณไม่มีสิทธิ์อนุมัติขั้นตอนนี้';
  END IF;

  INSERT INTO permit_approvals (permit_id, step, decision, decided_by, note)
  VALUES (p_permit_id, v_step, p_decision, auth.uid(), p_note);

  IF p_decision = 'rejected' THEN
    UPDATE permits SET status = 'rejected' WHERE id = p_permit_id;
  ELSE
    SELECT * INTO v_permit FROM permits WHERE id = p_permit_id;
    IF permit_next_step(v_permit) IS NULL THEN
      UPDATE permits SET status = 'approved' WHERE id = p_permit_id;
    END IF;
  END IF;

  RETURN (SELECT status FROM permits WHERE id = p_permit_id);
END
$$;

CREATE OR REPLACE FUNCTION public.change_permit_status(p_permit_id UUID, p_action TEXT, p_note TEXT DEFAULT NULL)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_from TEXT;
  v_to TEXT;
BEGIN
  IF NOT can('manage_permit_status') THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์เปลี่ยนสถานะงาน';
  END IF;

  SELECT status INTO v_from FROM permits WHERE id = p_permit_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบ Permit';
  END IF;

  v_to := CASE
    WHEN p_action = 'start' AND v_from = 'approved' THEN 'active'
    WHEN p_action = 'suspend' AND v_from = 'active' THEN 'suspended'
    WHEN p_action = 'resume' AND v_from = 'suspended' THEN 'active'
    WHEN p_action = 'close' AND v_from IN ('active', 'suspended') THEN 'closed'
  END;
  IF v_to IS NULL THEN
    RAISE EXCEPTION 'Permit สถานะ % ใช้คำสั่งนี้ไม่ได้', v_from;
  END IF;
  IF p_action = 'suspend' AND coalesce(trim(p_note), '') = '' THEN
    RAISE EXCEPTION 'กรุณาระบุเหตุผลที่ระงับงาน';
  END IF;

  UPDATE permits SET status = v_to WHERE id = p_permit_id;
  INSERT INTO permit_events (permit_id, action, from_status, to_status, note, acted_by)
  VALUES (p_permit_id, p_action, v_from, v_to, nullif(trim(p_note), ''), auth.uid());

  RETURN v_to;
END
$$;

CREATE OR REPLACE FUNCTION public.resolve_finding(p_finding_id UUID, p_note TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF NOT can('manage_findings') THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์ปิดข้อบกพร่อง';
  END IF;
  IF coalesce(trim(p_note), '') = '' THEN
    RAISE EXCEPTION 'กรุณาระบุการแก้ไขที่ทำ';
  END IF;

  UPDATE findings
  SET resolved = true, resolved_at = now(), resolved_by = auth.uid(), resolution_note = trim(p_note)
  WHERE id = p_finding_id AND NOT resolved;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบข้อบกพร่อง หรือปิดไปแล้ว';
  END IF;
END
$$;

CREATE OR REPLACE FUNCTION public.start_exam(p_course_code TEXT, p_badge_id UUID)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_course courses;
  v_badge badges;
  v_ids UUID[];
  v_attempt UUID;
BEGIN
  IF NOT can('run_exams') THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์จัดสอบ';
  END IF;

  SELECT * INTO v_course FROM courses WHERE code = p_course_code AND active;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบหลักสูตร หรือหลักสูตรนี้ปิดใช้งาน';
  END IF;

  SELECT * INTO v_badge FROM badges WHERE id = p_badge_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบผู้เข้าอบรม';
  END IF;
  IF my_role() = 'contractor' AND v_badge.company IS DISTINCT FROM my_company() THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์จัดสอบให้ผู้เข้าอบรมคนนี้';
  END IF;

  SELECT array_agg(id) INTO v_ids FROM (
    SELECT id FROM course_questions WHERE course_code = p_course_code ORDER BY random() LIMIT v_course.question_count
  ) q;
  IF v_ids IS NULL THEN
    RAISE EXCEPTION 'หลักสูตรนี้ยังไม่มีข้อสอบ';
  END IF;

  INSERT INTO exam_attempts (course_code, badge_id, question_ids, started_by)
  VALUES (p_course_code, p_badge_id, v_ids, auth.uid())
  RETURNING id INTO v_attempt;

  RETURN jsonb_build_object(
    'attempt_id', v_attempt,
    'questions', (
      SELECT jsonb_agg(jsonb_build_object('id', q.id, 'question', q.question, 'options', q.options) ORDER BY array_position(v_ids, q.id))
      FROM course_questions q WHERE q.id = ANY (v_ids)
    )
  );
END
$$;

CREATE OR REPLACE FUNCTION public.can_edit_badge_photo(p_badge_id TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT can('manage_badges') AND EXISTS (
    SELECT 1 FROM badges b WHERE b.id::text = p_badge_id AND (my_role() <> 'contractor' OR b.company = my_company())
  )
$$;

CREATE OR REPLACE FUNCTION public.can_attach_to_permit(p_permit_id TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM permits p WHERE p.id::text = p_permit_id AND (
      (my_role() IN ('safety', 'area_owner') AND (can('request_permits') OR can('manage_permit_status')))
      OR (my_role() = 'contractor' AND p.contractor_id = my_contractor_id() AND can('request_permits'))
    )
  )
$$;

CREATE OR REPLACE FUNCTION public.admin_set_profile(p_user_id UUID, p_full_name TEXT, p_role TEXT, p_contractor_id UUID DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF NOT can('manage_users') THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์กำหนดบทบาทผู้ใช้';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id = p_user_id) THEN
    RAISE EXCEPTION 'ไม่พบบัญชีผู้ใช้';
  END IF;
  IF p_user_id = auth.uid() AND p_role IS DISTINCT FROM 'safety' THEN
    RAISE EXCEPTION 'เปลี่ยนหรือยกเลิกสิทธิ์ของตัวเองไม่ได้';
  END IF;

  IF p_role IS NULL THEN
    UPDATE profiles SET active = false WHERE id = p_user_id;
    RETURN;
  END IF;

  IF p_role NOT IN ('safety', 'contractor', 'area_owner', 'manager') THEN
    RAISE EXCEPTION 'บทบาทไม่ถูกต้อง';
  END IF;
  IF p_role = 'contractor' AND p_contractor_id IS NULL THEN
    RAISE EXCEPTION 'บัญชีผู้รับเหมาต้องเลือกบริษัท';
  END IF;
  IF coalesce(trim(p_full_name), '') = '' THEN
    RAISE EXCEPTION 'กรุณาใส่ชื่อที่แสดง';
  END IF;

  INSERT INTO profiles (id, full_name, role, contractor_id, active)
  VALUES (p_user_id, trim(p_full_name), p_role, CASE WHEN p_role = 'contractor' THEN p_contractor_id END, true)
  ON CONFLICT (id) DO UPDATE
    SET full_name = EXCLUDED.full_name, role = EXCLUDED.role, contractor_id = EXCLUDED.contractor_id, active = true;
END
$$;

CREATE OR REPLACE FUNCTION public.admin_require_password_change(p_user_id UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF NOT can('manage_users') THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์จัดการผู้ใช้';
  END IF;
  UPDATE profiles SET must_change_password = true WHERE id = p_user_id;
END
$$;

CREATE OR REPLACE FUNCTION public.admin_list_users()
RETURNS TABLE (
  id UUID, email TEXT, full_name TEXT, role TEXT, active BOOLEAN,
  contractor_id UUID, contractor_name TEXT, created_at TIMESTAMPTZ, last_sign_in_at TIMESTAMPTZ
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT u.id, u.email::text, p.full_name, p.role, p.active, p.contractor_id, c.name, u.created_at, u.last_sign_in_at
  FROM auth.users u
  LEFT JOIN profiles p ON p.id = u.id
  LEFT JOIN contractors c ON c.id = p.contractor_id
  WHERE can('manage_users')
  ORDER BY u.created_at
$$;


-- ===== SUPABASE_PHASE15_JSA_PPE.sql
-- Phase 15: JSA hazards and PPE lists kept in the database and edited by safety officers. Safe to re-run.
-- permit_type_code NULL means the row applies to every permit type; otherwise it matches PERMIT_TYPES codes (HW-01, CS-02, ...).

CREATE TABLE IF NOT EXISTS jsa_hazards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  permit_type_code TEXT,
  hazard TEXT NOT NULL,
  control TEXT NOT NULL,
  level TEXT NOT NULL DEFAULT 'ปานกลาง' CHECK (level IN ('สูง', 'ปานกลาง', 'ต่ำ')),
  sort INTEGER NOT NULL DEFAULT 0,
  active BOOLEAN NOT NULL DEFAULT true
);

CREATE TABLE IF NOT EXISTS ppe_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  permit_type_code TEXT,
  label TEXT NOT NULL,
  required BOOLEAN NOT NULL DEFAULT true,
  sort INTEGER NOT NULL DEFAULT 0,
  active BOOLEAN NOT NULL DEFAULT true
);

ALTER TABLE jsa_hazards ENABLE ROW LEVEL SECURITY;
ALTER TABLE ppe_items ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON jsa_hazards, ppe_items FROM anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON jsa_hazards, ppe_items TO authenticated;

INSERT INTO role_permissions (role, permission, allowed)
SELECT r.role, 'manage_jsa_ppe', r.role = 'safety'
FROM (VALUES ('safety'), ('area_owner'), ('manager'), ('contractor')) AS r(role)
ON CONFLICT (role, permission) DO NOTHING;

DROP POLICY IF EXISTS jsa_hazards_select ON jsa_hazards;
DROP POLICY IF EXISTS jsa_hazards_manage ON jsa_hazards;
CREATE POLICY jsa_hazards_select ON jsa_hazards FOR SELECT TO authenticated USING (my_role() IS NOT NULL);
CREATE POLICY jsa_hazards_manage ON jsa_hazards FOR ALL TO authenticated
  USING (can('manage_jsa_ppe')) WITH CHECK (can('manage_jsa_ppe'));

DROP POLICY IF EXISTS ppe_items_select ON ppe_items;
DROP POLICY IF EXISTS ppe_items_manage ON ppe_items;
CREATE POLICY ppe_items_select ON ppe_items FOR SELECT TO authenticated USING (my_role() IS NOT NULL);
CREATE POLICY ppe_items_manage ON ppe_items FOR ALL TO authenticated
  USING (can('manage_jsa_ppe')) WITH CHECK (can('manage_jsa_ppe'));

-- Starting lists, matching what the app used to show. Only inserted while the tables are empty.
INSERT INTO jsa_hazards (permit_type_code, hazard, control, level, sort)
SELECT * FROM (VALUES
  ('HW-01', 'ประกายไฟติดวัสดุไวไฟ', 'เคลื่อนย้ายวัสดุไวไฟออกรัศมี 11 เมตร คลุมผ้ากันไฟ จัดผู้เฝ้าระวังไฟ', 'สูง', 1),
  ('HW-01', 'ไอระเหยสารไวไฟในพื้นที่', 'ตรวจวัดก๊าซก่อนเริ่มงานและทุก 2 ชั่วโมง ต้องต่ำกว่า 10% LEL', 'สูง', 2),
  ('HW-01', 'ควันเชื่อมและฟูมโลหะ', 'ติดตั้งพัดลมดูดอากาศเฉพาะจุด สวมหน้ากากกรองฟูม', 'ปานกลาง', 3),
  ('HW-01', 'พลังงานความร้อนและไอน้ำค้างในระบบ', 'ตัดแยกพลังงาน ระบายแรงดัน ล็อกและแขวนป้าย (LOTO)', 'สูง', 4),
  (NULL, 'ตกจากบันไดและนั่งร้าน', 'ใช้นั่งร้านที่ผ่านการตรวจ ติดป้ายสีเขียว และสวมเข็มขัดนิรภัยแบบเต็มตัว', 'ปานกลาง', 5),
  ('CS-02', 'ออกซิเจนไม่เพียงพอหรือก๊าซพิษสะสม', 'ตรวจวัดบรรยากาศก่อนเข้าและต่อเนื่อง ระบายอากาศ และมีผู้เฝ้าระวังที่ปากทางเข้า', 'สูง', 1),
  ('WH-03', 'ตกจากที่สูง', 'ใช้จุดยึดที่รับน้ำหนักได้ สวมเข็มขัดนิรภัยเต็มตัวตลอดเวลา และกั้นเขตด้านล่าง', 'สูง', 1),
  ('EL-04', 'ไฟฟ้าดูดจากวงจรที่ยังมีไฟ', 'ตัดแยกพลังงาน ล็อกและแขวนป้าย ทดสอบว่าไม่มีแรงดันก่อนเริ่มงาน', 'สูง', 1),
  ('CH-07', 'สารเคมีกระเด็นหรือรั่วไหล', 'สวม PPE ตาม SDS เตรียมชุดซับสารเคมี และมีจุดล้างตาใกล้พื้นที่', 'สูง', 1)
) AS seed(permit_type_code, hazard, control, level, sort)
WHERE NOT EXISTS (SELECT 1 FROM jsa_hazards);

INSERT INTO ppe_items (permit_type_code, label, required, sort)
SELECT * FROM (VALUES
  (NULL, 'หมวกนิรภัย', true, 1),
  (NULL, 'แว่นตานิรภัย', true, 2),
  (NULL, 'รองเท้านิรภัย', true, 3),
  (NULL, 'ถุงมือหนัง', true, 4),
  (NULL, 'ที่อุดหูลดเสียง', false, 5),
  ('HW-01', 'หน้ากากเชื่อม', true, 1),
  ('HW-01', 'ชุดกันประกายไฟ', true, 2),
  ('HW-01', 'หน้ากากกรองฟูม', true, 3),
  ('WH-03', 'เข็มขัดนิรภัยแบบเต็มตัว', true, 1),
  ('CS-02', 'เครื่องตรวจวัดก๊าซติดตัว', true, 1),
  ('CH-07', 'ชุดป้องกันสารเคมี', true, 1)
) AS seed(permit_type_code, label, required, sort)
WHERE NOT EXISTS (SELECT 1 FROM ppe_items);


-- ===== SUPABASE_PHASE16_JSA_PPE_MANUAL.sql
-- Phase 16: replace the sample JSA/PPE lists with entries taken from
-- "คู่มือว่าด้วยความปลอดภัยในการทำงานสำหรับผู้รับจ้าง" (กองอาชีวอนามัยและความปลอดภัย).
-- Each control measure cites the manual section it comes from. Safe to re-run: rows are matched by text.

-- Remove only the untouched sample rows added by SUPABASE_PHASE15_JSA_PPE.sql.
DELETE FROM jsa_hazards WHERE hazard IN (
  'ประกายไฟติดวัสดุไวไฟ', 'ไอระเหยสารไวไฟในพื้นที่', 'ควันเชื่อมและฟูมโลหะ', 'พลังงานความร้อนและไอน้ำค้างในระบบ',
  'ตกจากบันไดและนั่งร้าน', 'ออกซิเจนไม่เพียงพอหรือก๊าซพิษสะสม', 'ตกจากที่สูง', 'ไฟฟ้าดูดจากวงจรที่ยังมีไฟ',
  'สารเคมีกระเด็นหรือรั่วไหล'
);
DELETE FROM ppe_items WHERE label IN (
  'หมวกนิรภัย', 'แว่นตานิรภัย', 'รองเท้านิรภัย', 'ถุงมือหนัง', 'ที่อุดหูลดเสียง', 'หน้ากากเชื่อม',
  'ชุดกันประกายไฟ', 'หน้ากากกรองฟูม', 'เข็มขัดนิรภัยแบบเต็มตัว', 'เครื่องตรวจวัดก๊าซติดตัว', 'ชุดป้องกันสารเคมี'
);

INSERT INTO jsa_hazards (permit_type_code, hazard, control, level, sort)
SELECT v.permit_type_code, v.hazard, v.control, v.level, v.sort
FROM (VALUES
  -- ใช้กับทุกประเภทงาน
  (NULL, 'ไม่สวมอุปกรณ์คุ้มครองความปลอดภัยส่วนบุคคล', 'สวม PPE ให้เหมาะกับความเสี่ยงของงานตลอดเวลาที่อยู่ในพื้นที่ปฏิบัติงาน และตรวจสภาพอุปกรณ์ให้พร้อมใช้ก่อนเริ่มงาน (คู่มือข้อ 4.9)', 'ปานกลาง', 1),
  (NULL, 'ผู้ไม่เกี่ยวข้องเข้าเขตปฏิบัติงาน', 'กั้นเขตอันตรายและติดป้ายเตือนให้ชัดเจนทุกครั้งที่ปฏิบัติงาน (ข้อ 4.10, 4.11.1)', 'ปานกลาง', 2),
  (NULL, 'ผู้ปฏิบัติงานไม่ผ่านการอบรมสำหรับงานที่ต้องมีใบรับรอง', 'ตรวจใบรับรองการอบรมก่อนเริ่มงาน ผู้ใช้เครื่องเชื่อมไฟฟ้า เครื่องเชื่อมแก๊ส รถยก และปั้นจั่น ต้องผ่านการอบรมตามที่กฎหมายกำหนด (ข้อ 4.10)', 'สูง', 3),
  (NULL, 'พื้นที่ทำงานไม่เป็นระเบียบ กีดขวางทางออกฉุกเฉิน', 'จัดเก็บวัสดุและเครื่องมือให้เรียบร้อยทุกวัน และให้ผู้ปฏิบัติงานทราบตำแหน่งทางออกฉุกเฉินและอุปกรณ์ดับเพลิงในพื้นที่ (ข้อ 4.10)', 'ต่ำ', 4),
  (NULL, 'เกิดเหตุฉุกเฉินระหว่างปฏิบัติงาน', 'ชี้แจงจุดรวมพล เส้นทางหนีไฟ และผู้ที่ต้องแจ้งเหตุก่อนเริ่มงาน หยุดงานและปิดแหล่งจ่ายพลังงานทันทีเมื่อได้ยินสัญญาณ (ข้อ 4.11.11)', 'ปานกลาง', 5),

  -- HW-01 งานที่มีความร้อนและประกายไฟ
  ('HW-01', 'ประกายไฟติดวัสดุไวไฟในพื้นที่ทำงาน', 'เคลื่อนย้ายวัสดุไวไฟออกจากบริเวณ และติดตั้งผ้ากันไฟที่ทนไฟ อยู่ในสภาพดี ไม่มีส่วนประกอบพลาสติกหรือแร่ใยหิน พร้อมเก็บใบรับรองไว้ตรวจสอบ (ข้อ 4.11.4)', 'สูง', 1),
  ('HW-01', 'บรรยากาศมีไอหรือก๊าซไวไฟ', 'ตรวจวัด %LEL ก่อนเริ่มงานต้องได้ 0% จึงอนุญาตให้ทำงาน และตรวจวัดซ้ำอย่างน้อยทุก 2 ชั่วโมง (ข้อ 4.11.4)', 'สูง', 2),
  ('HW-01', 'ไฟคุกรุ่นลุกลามหลังเลิกงาน', 'จัดผู้เฝ้าระวังไฟอย่างน้อย 1 คนต่อ 1 งาน และเฝ้าระวังต่อเนื่องอีกอย่างน้อย 30 นาทีหลังจบงานเชื่อม ตัด เจียร จึงออกจากพื้นที่ได้ (ข้อ 4.11.4)', 'สูง', 3),
  ('HW-01', 'อุปกรณ์ดับเพลิงไม่พร้อมใช้ ณ จุดงาน', 'เตรียมถังดับเพลิงชนิดเคมีแห้งขนาดไม่น้อยกว่า 15 ปอนด์ มาตรฐานไม่ต่ำกว่า 6A 20B อย่างน้อย 2 เครื่อง ตั้งไว้ในจุดที่หยิบใช้ได้ทันที และผ่านการตรวจสอบก่อนเริ่มงาน (ข้อ 4.8, 4.11.10)', 'สูง', 4),
  ('HW-01', 'ถังก๊าซล้ม รั่ว หรือวางใกล้ความร้อน', 'วางถังก๊าซตั้งตรงบนฐานที่มั่นคง ยึดกันล้ม ห่างจากความร้อนและเปลวไฟ ปิดฝาครอบวาล์วเมื่อเลิกใช้ และเก็บถังออกซิเจนห่างจากถังก๊าซไวไฟอย่างน้อย 6 เมตร (ข้อ 4.11.3, 4.11.10)', 'สูง', 5),
  ('HW-01', 'สายและข้อต่อก๊าซชำรุดหรือถูกทับ', 'ตรวจสายก่อนใช้งานทุกครั้ง ต้องไม่มีรอยรั่วหรือแตกหัก ต่อกับถังให้แน่นด้วยแหวนหรือ Clamp และแขวนสายที่ข้ามทางสัญจรให้พ้นศีรษะหรือมีไม้กันรถทับ (ข้อ 4.11.3)', 'ปานกลาง', 6),

  -- CS-02 งานในที่อับอากาศ
  ('CS-02', 'ออกซิเจนไม่เพียงพอหรือมีก๊าซพิษสะสม', 'ตรวจวัดบรรยากาศก่อนเข้าทำงานทุกครั้งด้วยเครื่องที่ผ่านการสอบเทียบ ออกซิเจนต้องอยู่ระหว่าง 19.5–20.5% และต้องไม่มีก๊าซพิษ จึงอนุญาตให้ลงปฏิบัติงาน (ข้อ 4.11.5)', 'สูง', 1),
  ('CS-02', 'อากาศไม่ถ่ายเทระหว่างปฏิบัติงาน', 'ระบายอากาศก่อนลงและตลอดเวลาที่ทำงาน ด้วย Air Blower, Exhaust Fan หรือ Air Ejector (ข้อ 4.11.5)', 'สูง', 2),
  ('CS-02', 'ไม่มีผู้ช่วยเหลือประจำช่องทางเข้าออก', 'จัดผู้ช่วยเหลือที่ผ่านการอบรมอย่างน้อย 1 คนต่อ 1 ช่องทางเข้าออก และแสดงรายชื่อผู้เข้าทำงานพร้อมบัตรประจำตัวที่ทางเข้า (ข้อ 4.11.5)', 'สูง', 3),
  ('CS-02', 'ไฟฟ้าดูดจากอุปกรณ์ให้แสงสว่างในที่อับอากาศ', 'ใช้ไฟแสงสว่างที่มีแรงดันไม่เกิน 24 โวลต์ พร้อมจัดเตรียมหม้อแปลงแรงดันให้เหมาะสม (ข้อ 4.11.5)', 'ปานกลาง', 4),
  ('CS-02', 'ช่วยเหลือผู้ประสบเหตุในหลุมหรือบ่อแนวดิ่งไม่ได้', 'เตรียมอุปกรณ์ช่วยชีวิต เช่น ขาหยั่งสามขา (Tripod) และเข็มขัดนิรภัยชนิดเต็มตัว เมื่อต้องลงปฏิบัติงานในหลุมบ่อแนวดิ่งลึกเกิน 2 เมตร (ข้อ 4.11.5)', 'สูง', 5),
  ('CS-02', 'ผู้ปฏิบัติงานมีภาวะสุขภาพที่เป็นอันตราย', 'ผู้เข้าทำงานต้องผ่านการอบรมและตรวจสุขภาพตามที่กำหนด ผู้มีโรคทางเดินหายใจ โรคหัวใจ หรือโรคที่แพทย์เห็นว่าเป็นอันตราย ห้ามลงปฏิบัติงาน (ข้อ 4.11.5)', 'สูง', 6),
  ('CS-02', 'ใช้อากาศจากแหล่งที่ไม่ปลอดภัยกับเครื่องช่วยหายใจ', 'กรณีต้องใช้เครื่องช่วยหายใจแบบอากาศอัด (BA) ให้ใช้อากาศจากถังอัดอากาศเท่านั้น ห้ามใช้อากาศจากเครื่องอัดอากาศ (Air Compressor) (ข้อ 4.11.5)', 'สูง', 7),

  -- WH-03 งานบนที่สูง (รวมงานนั่งร้าน)
  ('WH-03', 'ตกจากที่สูงตั้งแต่ 2 เมตรขึ้นไป', 'งานบนที่สูงที่มีผู้ปฏิบัติงานเกิน 2 คน ต้องจัดให้มีนั่งร้าน หากไม่เกิน 2 คน ให้ใช้บันได รถกระเช้า หรืออุปกรณ์ที่เหมาะสมแทนได้ (ข้อ 4.11.6)', 'สูง', 1),
  ('WH-03', 'ทำงานสูงเกิน 4 เมตรโดยไม่มีนั่งร้าน', 'ใช้เข็มขัดนิรภัยแบบเต็มตัวชนิด 2 ตะขอ (Full Body Harness, Double Lanyard) หรือสายช่วยชีวิตที่ตรึงกับโครงสร้างที่มั่นคงแข็งแรงตลอดเวลาทำงาน (ข้อ 4.9, 4.11.6)', 'สูง', 2),
  ('WH-03', 'วัสดุหรือเครื่องมือตกใส่ผู้ที่อยู่ด้านล่าง', 'ติดตาข่ายนิรภัยเมื่อด้านล่างเป็นทางสัญจร กั้นเขตและติดป้ายเตือนด้านล่าง ขนย้ายวัสดุด้วยเชือกผูกแล้วหย่อนลง ห้ามโยนลงมา (ข้อ 4.11.6)', 'สูง', 3),
  ('WH-03', 'นั่งร้านไม่มั่นคงหรือไม่ผ่านการตรวจสอบ', 'แจ้งผู้ควบคุมงานตรวจสอบความปลอดภัยของนั่งร้านก่อนใช้งาน ยึดโยงค้ำยันกับพื้นหรือโครงสร้างให้มั่นคง และให้วิศวกรควบคุมเมื่อใช้นั่งร้านสูงตั้งแต่ 4 เมตรขึ้นไปหรือนั่งร้านห้อยแขวน (ข้อ 4.11.7)', 'สูง', 4),
  ('WH-03', 'บรรทุกน้ำหนักหรือจำนวนคนบนนั่งร้านเกินกำหนด', 'ติดป้ายแสดงน้ำหนักบรรทุกใช้งานสูงสุดและจำนวนผู้ปฏิบัติงานสูงสุดของนั่งร้านแต่ละชั้นให้เห็นชัดเจน (ข้อ 4.11.7)', 'ปานกลาง', 5),
  ('WH-03', 'ฝนตก ลมแรง หรือพายุฝนฟ้าคะนองขณะทำงานบนที่สูง', 'หยุดปฏิบัติงานบนที่สูงทันที และตรวจสอบความมั่นคงของนั่งร้านก่อนกลับเข้าทำงานอีกครั้ง (ข้อ 4.11.6, 4.11.7)', 'สูง', 6),

  -- EL-04 งานระบบไฟฟ้า / LOTO
  ('EL-04', 'ไฟฟ้าดูดจากวงจรที่ยังมีกระแสไฟ', 'ตัดแยกแหล่งจ่ายไฟ ล็อกและติดป้ายแสดงการดำเนินการให้เห็นชัดเจน แล้วทดสอบว่าไม่มีแรงดันก่อนเริ่มงาน (ข้อ 4.10, 4.11.1)', 'สูง', 1),
  ('EL-04', 'ทำงานกับอุปกรณ์ไฟฟ้าขณะร่างกายหรือเสื้อผ้าเปียกน้ำ', 'ดูแลให้ผู้ปฏิบัติงานแต่งกายรัดกุมและไม่สวมเครื่องนุ่งห่มที่เปียกน้ำขณะทำงานเกี่ยวกับเครื่องใช้ไฟฟ้า (ข้อ 4.11.1)', 'ปานกลาง', 2),
  ('EL-04', 'ผู้ไม่เกี่ยวข้องเข้าใกล้ตู้ไฟหรือแผงจ่ายไฟที่เปิดอยู่', 'กั้นเขตและติดป้ายห้ามเข้าบริเวณที่เปิดตู้ไฟ พร้อมจัดผู้ควบคุมงานดูแลตลอดเวลาที่ปฏิบัติงาน (ข้อ 4.10, 4.11.1)', 'ปานกลาง', 3),

  -- EX-05 งานขุดเจาะและงานดิน
  ('EX-05', 'ดินพังทลายในร่องขุดหรือหลุม', 'ขุดร่องดินให้มีความลาดเอียงเพียงพอ หรือติดตั้งชีทไพล์ (Sheet Pile) เสาเข็มพืด ปลอกเหล็ก หรือค้ำยัน เมื่อขุดลึกเกิน 2 เมตร (ข้อ 4.11.8)', 'สูง', 1),
  ('EX-05', 'ขุดโดนท่อประปาหรือสายไฟใต้ดิน', 'ตรวจสอบแผนผังแนวท่อและสาธารณูปโภคก่อนขุด หากพบสิ่งบอกเหตุ เช่น แผ่นอิฐหรือเครื่องหมายเตือน ให้หยุดงานและแจ้งผู้ควบคุมงานทันที พร้อมทำเครื่องหมายไว้ (ข้อ 4.11.8)', 'สูง', 2),
  ('EX-05', 'คนหรือยานพาหนะตกลงในหลุมที่ขุด', 'ล้อมรั้วแสดงขอบเขตและติดป้ายเตือนอันตรายให้ชัดเจน เวลากลางคืนต้องมีแสงสว่างเพียงพอและมีสัญญาณไฟกระพริบหรือป้ายสะท้อนแสง (ข้อ 4.11.8)', 'สูง', 3),
  ('EX-05', 'อากาศไม่ถ่ายเทหรือมีน้ำขังในหลุมขุด', 'จัดให้มีการถ่ายเทอากาศอย่างเพียงพอ และเตรียมเครื่องสูบน้ำไว้ตลอดเวลาทำงานกรณีมีน้ำใต้ดิน (ข้อ 4.11.8)', 'ปานกลาง', 4),
  ('EX-05', 'ทำงานกลางแจ้งขณะฝนตกหรือมีพายุ', 'หยุดปฏิบัติงานกลางแจ้งทันที และตรวจสอบสภาพพื้นที่ปฏิบัติงานหลังฝนหยุดทุกครั้งก่อนเริ่มงานใหม่ (ข้อ 4.11.8)', 'ปานกลาง', 5),

  -- LF-06 งานยกของหนักด้วยปั้นจั่น
  ('LF-06', 'ปั้นจั่นหรืออุปกรณ์ช่วยยกชำรุด', 'ใช้เฉพาะปั้นจั่นและอุปกรณ์ช่วยยกที่ผ่านการตรวจสอบและทดสอบจากวิศวกรแล้ว พร้อมแสดงเอกสารก่อนเริ่มงาน (ข้อ 4.11.2)', 'สูง', 1),
  ('LF-06', 'ผู้ปฏิบัติงานยกไม่ผ่านการอบรม', 'ผู้บังคับปั้นจั่น ผู้ให้สัญญาณ ผู้ผูกรัดยึดเกาะวัสดุ และผู้ควบคุมงาน ต้องผ่านการอบรมตามที่กฎหมายกำหนด (ข้อ 4.11.2)', 'สูง', 2),
  ('LF-06', 'ของตกจากการยกเกินพิกัดหรือผูกรัดไม่แน่น', 'ผู้ควบคุมงานต้องตรวจสอบน้ำหนักของอุปกรณ์ที่จะยกและการยึดเกาะให้แน่นหนาก่อนยกทุกครั้ง (ข้อ 4.11.2)', 'สูง', 3),
  ('LF-06', 'มีผู้ปฏิบัติงานอยู่ใต้แนวยก', 'กำหนดเขตห้ามเข้าใต้แนวยกให้ชัดเจน และให้ผู้ควบคุมงานอยู่ควบคุมจนกระทั่งการยกเคลื่อนย้ายเสร็จสิ้น (ข้อ 4.11.2)', 'สูง', 4),

  -- CH-07 งานสารเคมีอันตราย
  ('CH-07', 'สัมผัสสารเคมีโดยตรงหรือสารเคมีกระเด็น', 'ศึกษาเอกสารข้อมูลความปลอดภัย (SDS) ก่อนใช้งานทุกครั้ง สวม PPE ตามที่กำหนด และหลีกเลี่ยงการสัมผัสสารเคมีโดยตรง (ข้อ 4.11.9)', 'สูง', 1),
  ('CH-07', 'สารเคมีเข้าตาหรือถูกผิวหนัง', 'ต้องทราบตำแหน่งอ่างล้างตา ฝักบัวฉุกเฉิน และตู้ยาปฐมพยาบาลก่อนเริ่มงาน หากถูกสารเคมีให้ล้างด้วยน้ำสะอาดอย่างน้อย 15 นาที ถอดเสื้อผ้าที่เปื้อนออก แล้วพบแพทย์ทันที (ข้อ 4.11.9)', 'สูง', 2),
  ('CH-07', 'ฝุ่นหรือไอสารเคมีฟุ้งกระจายในพื้นที่ทำงาน', 'ลดปริมาณความเข้มข้นที่แหล่งกำเนิด หากทำไม่ได้ต้องใช้หน้ากากพร้อมตลับกรองที่เหมาะกับชนิดสารเคมีที่ใช้ (ข้อ 4.9, 4.11.9)', 'สูง', 3),
  ('CH-07', 'สารเคมีหกรั่วไหลหรือถูกทิ้งลงท่อระบายน้ำ', 'เตรียมวัสดุซับสารเคมีไว้ประจำจุดงาน ทำความสะอาดทันทีที่หกรั่วไหล และห้ามเทสารไวไฟหรือวัสดุมีพิษลงท่อระบายน้ำ (ข้อ 4.11.9, 4.11.10)', 'สูง', 4),
  ('CH-07', 'รับประทานอาหารหรือสูบบุหรี่ในพื้นที่สารเคมี', 'ห้ามรับประทานอาหาร เครื่องดื่ม หรือสูบบุหรี่ขณะทำงานกับสารเคมี และต้องชำระล้างร่างกายและพื้นที่ทุกครั้งหลังปฏิบัติงาน (ข้อ 4.11.9)', 'ปานกลาง', 5),

  -- GN-08 งานทั่วไปในพื้นที่ผลิต (อ้างอิงข้อกำหนดงานเครื่องจักร)
  ('GN-08', 'ถูกหนีบหรือดึงเข้าเครื่องจักร', 'ตรวจสภาพเครื่องมือกลให้พร้อมใช้ก่อนเริ่มงานทุกวัน แต่งกายรัดกุม รวบผมให้เรียบร้อย และห้ามสวมเครื่องประดับขณะทำงานกับเครื่องจักร (ข้อ 4.11.1)', 'สูง', 1),
  ('GN-08', 'เครื่องจักรเคลื่อนที่ชนผู้ปฏิบัติงาน', 'เครื่องมือกลที่ขับเคลื่อนได้ต้องมองเห็นด้านหลังได้ หรือมีสัญญาณเสียงเตือนถอยหลัง หรือมีผู้ให้สัญญาณ (ข้อ 4.11.1)', 'ปานกลาง', 2),
  ('GN-08', 'เศษวัสดุกระเด็นเข้าตาจากงานเจียร ตัด หรือกลึง', 'สวมแว่นตานิรภัยหรือหน้ากากชนิดใส ถุงมือ และรองเท้าพื้นยางหุ้มส้นตลอดเวลาทำงาน (ข้อ 4.9)', 'ปานกลาง', 3),
  ('GN-08', 'บาดเจ็บจากการยกและขนย้ายวัสดุ', 'ใช้อุปกรณ์ช่วยยกเมื่อของมีน้ำหนักมาก และสวมรองเท้านิรภัยหัวโลหะ ถุงมือหนัง และหมวกแข็งตลอดเวลาที่ยกขนย้ายติดตั้ง (ข้อ 4.9)', 'ปานกลาง', 4)
) AS v(permit_type_code, hazard, control, level, sort)
WHERE NOT EXISTS (
  SELECT 1 FROM jsa_hazards j WHERE j.hazard = v.hazard AND j.permit_type_code IS NOT DISTINCT FROM v.permit_type_code
);

INSERT INTO ppe_items (permit_type_code, label, required, sort)
SELECT v.permit_type_code, v.label, v.required, v.sort
FROM (VALUES
  -- ใช้กับทุกประเภทงาน (ข้อ 4.9, 4.11.1)
  (NULL, 'หมวกนิรภัย', true, 1),
  (NULL, 'แว่นตานิรภัย (ห้ามใช้เลนส์สีดำในเวลากลางคืน)', true, 2),
  (NULL, 'รองเท้านิรภัยหัวโลหะ พื้นยางหุ้มส้น', true, 3),
  (NULL, 'ถุงมือที่เหมาะกับลักษณะงาน', true, 4),
  (NULL, 'อุปกรณ์ลดเสียง (ที่อุดหูหรือที่ครอบหู)', false, 5),
  (NULL, 'หน้ากากกันฝุ่น', false, 6),

  -- HW-01 งานเชื่อม ตัด เจียร (ข้อ 4.9)
  ('HW-01', 'กระบังหน้าลดแสงหรือแว่นตาลดแสงสำหรับงานเชื่อม', true, 1),
  ('HW-01', 'ถุงมือหนังสำหรับงานเชื่อม', true, 2),
  ('HW-01', 'ชุดกันสะเก็ดไฟ', true, 3),
  ('HW-01', 'หน้ากากกรองฟูมโลหะ', true, 4),

  -- CS-02 งานในที่อับอากาศ (ข้อ 4.11.5)
  ('CS-02', 'เครื่องตรวจวัดก๊าซที่ผ่านการสอบเทียบ', true, 1),
  ('CS-02', 'เข็มขัดนิรภัยชนิดเต็มตัวพร้อมสายช่วยชีวิต', true, 2),
  ('CS-02', 'ขาหยั่งสามขา (Tripod) สำหรับหลุมลึกเกิน 2 เมตร', true, 3),
  ('CS-02', 'เครื่องช่วยหายใจแบบอากาศอัด (BA) เมื่อจำเป็น', false, 4),

  -- WH-03 งานบนที่สูงและนั่งร้าน (ข้อ 4.9, 4.11.6)
  ('WH-03', 'เข็มขัดนิรภัยแบบเต็มตัวชนิด 2 ตะขอ (Double Lanyard)', true, 1),
  ('WH-03', 'สายช่วยชีวิตและจุดยึดที่มั่นคง', true, 2),

  -- EL-04 งานระบบไฟฟ้า
  ('EL-04', 'ถุงมือกันไฟฟ้า', true, 1),
  ('EL-04', 'รองเท้านิรภัยชนิดฉนวน', true, 2),

  -- EX-05 งานขุดเจาะ
  ('EX-05', 'เสื้อสะท้อนแสง', true, 1),

  -- LF-06 งานยกด้วยปั้นจั่น
  ('LF-06', 'เสื้อสะท้อนแสง', true, 1),
  ('LF-06', 'ถุงมือหนังสำหรับผูกรัดวัสดุ', true, 2),

  -- CH-07 งานสารเคมี (ข้อ 4.9, 4.11.9)
  ('CH-07', 'ถุงมือยางกันสารเคมี', true, 1),
  ('CH-07', 'แว่นครอบตากันสารเคมี (Goggles)', true, 2),
  ('CH-07', 'ชุดป้องกันสารเคมี', true, 3),
  ('CH-07', 'หน้ากากพร้อมตลับกรองที่เหมาะกับสารเคมีที่ใช้', true, 4)
) AS v(permit_type_code, label, required, sort)
WHERE NOT EXISTS (
  SELECT 1 FROM ppe_items p WHERE p.label = v.label AND p.permit_type_code IS NOT DISTINCT FROM v.permit_type_code
);


-- ===== SUPABASE_PHASE17_PERMIT_PPE.sql
-- Phase 17: remember which PPE was selected on each permit. Safe to re-run.
-- Stored as the list of labels, so the record keeps what was chosen even if the PPE catalogue changes later.

ALTER TABLE permits ADD COLUMN IF NOT EXISTS ppe TEXT[] NOT NULL DEFAULT '{}';


-- ===== SUPABASE_PHASE18_DELETE.sql
-- Phase 18: delete contractor companies and remove badge photos. Safe to re-run.
-- A company can only be deleted when nothing refers to it; the app checks this first and the foreign keys enforce it too.

GRANT DELETE ON contractors TO authenticated;

DROP POLICY IF EXISTS contractors_delete ON contractors;
CREATE POLICY contractors_delete ON contractors FOR DELETE TO authenticated
  USING (can('manage_contractors'));

-- Clears the photo reference and returns the old path so the app can delete the file from storage.
CREATE OR REPLACE FUNCTION public.clear_badge_photo(p_badge_id UUID) RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_old TEXT;
BEGIN
  IF NOT can_edit_badge_photo(p_badge_id::text) THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์ลบรูปของบัตรนี้';
  END IF;
  SELECT photo_path INTO v_old FROM badges WHERE id = p_badge_id;
  UPDATE badges SET photo_path = NULL WHERE id = p_badge_id;
  RETURN v_old;
END
$$;

REVOKE ALL ON FUNCTION public.clear_badge_photo(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.clear_badge_photo(UUID) TO authenticated;


-- ===== SUPABASE_PHASE19_DELETE_BADGE.sql
-- Phase 19: delete badges. Safe to re-run.
-- Safety officers can delete any badge. Contractors can withdraw their own pending requests but not issued cards.
-- Exam results keep their history (badge_id is cleared, the name and course stay).

GRANT DELETE ON badges TO authenticated;

DROP POLICY IF EXISTS badges_delete ON badges;
CREATE POLICY badges_delete ON badges FOR DELETE TO authenticated
  USING (
    can('manage_badges') AND (
      my_role() <> 'contractor'
      OR (company = my_company() AND status <> 'issued')
    )
  );


-- ===== SUPABASE_PHASE20_DELETE_PERMIT.sql
-- Phase 20: delete work permit requests. Safe to re-run.
-- Safety officers can delete a request that is still pending or was rejected (its approval history and attachments go with it).
-- Contractors can withdraw their own pending request, as long as nobody has decided on it yet.
-- Approved, active, suspended or closed permits are never deleted, so the work record is kept.

GRANT DELETE ON permits TO authenticated;

DROP POLICY IF EXISTS permits_delete ON permits;
CREATE POLICY permits_delete ON permits FOR DELETE TO authenticated
  USING (
    (my_role() = 'safety' AND can('approve_permits') AND status IN ('pending', 'rejected'))
    OR (
      my_role() = 'contractor' AND can('request_permits') AND status = 'pending'
      AND contractor_id = my_contractor_id()
      AND NOT EXISTS (SELECT 1 FROM permit_approvals a WHERE a.permit_id = permits.id)
    )
  );


-- ===== SUPABASE_PHASE21_MULTI_WORK_TYPES.sql
-- Phase 21: one permit can cover several work types. Safe to re-run.
-- work_types holds the selected type codes (e.g. {HW-01, CS-02}); permits.type keeps a readable label for older screens.

ALTER TABLE permits ADD COLUMN IF NOT EXISTS work_types TEXT[] NOT NULL DEFAULT '{}';


-- ===== SUPABASE_PHASE22_PRETEST.sql
-- Phase 22: pre-test (ข้อสอบก่อนอบรม) before the video. Safe to re-run.
-- stage = 'pre' is the pre-test bank / attempt; 'post' keeps the existing exam behaviour.
-- Pre-test scores are kept in exam_attempts only, so they never change pass rates or badge training status.

ALTER TABLE course_questions ADD COLUMN IF NOT EXISTS stage TEXT NOT NULL DEFAULT 'post' CHECK (stage IN ('pre', 'post'));
ALTER TABLE exam_attempts ADD COLUMN IF NOT EXISTS stage TEXT NOT NULL DEFAULT 'post' CHECK (stage IN ('pre', 'post'));

-- Pre-test: draws every pre-test question (random order). Returns attempt_id null when the course has no pre-test.
-- Post-test: draws question_count questions from the post bank, as before.
DROP FUNCTION IF EXISTS public.start_exam(TEXT, UUID);

CREATE OR REPLACE FUNCTION public.start_exam(p_course_code TEXT, p_badge_id UUID, p_stage TEXT DEFAULT 'post')
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_course courses;
  v_badge badges;
  v_ids UUID[];
  v_attempt UUID;
BEGIN
  IF p_stage NOT IN ('pre', 'post') THEN
    RAISE EXCEPTION 'ประเภทข้อสอบไม่ถูกต้อง';
  END IF;
  IF NOT can('run_exams') THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์จัดสอบ';
  END IF;

  SELECT * INTO v_course FROM courses WHERE code = p_course_code AND active;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบหลักสูตร หรือหลักสูตรนี้ปิดใช้งาน';
  END IF;

  SELECT * INTO v_badge FROM badges WHERE id = p_badge_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบผู้เข้าอบรม';
  END IF;
  IF my_role() = 'contractor' AND v_badge.company IS DISTINCT FROM my_company() THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์จัดสอบให้ผู้เข้าอบรมคนนี้';
  END IF;

  IF p_stage = 'pre' THEN
    SELECT array_agg(id) INTO v_ids FROM (
      SELECT id FROM course_questions WHERE course_code = p_course_code AND stage = 'pre' ORDER BY random()
    ) q;
    IF v_ids IS NULL THEN
      RETURN jsonb_build_object('attempt_id', NULL, 'questions', '[]'::jsonb);
    END IF;
  ELSE
    SELECT array_agg(id) INTO v_ids FROM (
      SELECT id FROM course_questions WHERE course_code = p_course_code AND stage = 'post' ORDER BY random() LIMIT v_course.question_count
    ) q;
    IF v_ids IS NULL THEN
      RAISE EXCEPTION 'หลักสูตรนี้ยังไม่มีข้อสอบ';
    END IF;
  END IF;

  INSERT INTO exam_attempts (course_code, badge_id, question_ids, started_by, stage)
  VALUES (p_course_code, p_badge_id, v_ids, auth.uid(), p_stage)
  RETURNING id INTO v_attempt;

  RETURN jsonb_build_object(
    'attempt_id', v_attempt,
    'questions', (
      SELECT jsonb_agg(jsonb_build_object('id', q.id, 'question', q.question, 'options', q.options) ORDER BY array_position(v_ids, q.id))
      FROM course_questions q WHERE q.id = ANY (v_ids)
    )
  );
END
$$;

-- Pre-test: grades and returns only the score (no results row, no badge change).
-- Post-test: records the result and refreshes the badge's training status, and returns the latest pre-test score for comparison.
CREATE OR REPLACE FUNCTION public.submit_exam(p_attempt_id UUID, p_answers JSONB)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_attempt exam_attempts;
  v_course courses;
  v_badge badges;
  v_total INTEGER;
  v_correct INTEGER;
  v_score INTEGER;
  v_passed BOOLEAN;
  v_required INTEGER;
  v_passed_required INTEGER;
  v_pre INTEGER;
BEGIN
  SELECT * INTO v_attempt FROM exam_attempts WHERE id = p_attempt_id FOR UPDATE;
  IF NOT FOUND OR v_attempt.started_by <> auth.uid() THEN
    RAISE EXCEPTION 'ไม่พบการสอบนี้';
  END IF;
  IF v_attempt.submitted_at IS NOT NULL THEN
    RAISE EXCEPTION 'ส่งคำตอบของการสอบนี้ไปแล้ว';
  END IF;

  SELECT * INTO v_course FROM courses WHERE code = v_attempt.course_code;
  SELECT * INTO v_badge FROM badges WHERE id = v_attempt.badge_id;

  v_total := cardinality(v_attempt.question_ids);
  SELECT count(*) INTO v_correct
  FROM course_questions q
  WHERE q.id = ANY (v_attempt.question_ids)
    AND jsonb_typeof(p_answers -> q.id::text) = 'number'
    AND (p_answers ->> q.id::text)::int = q.correct_index;

  v_score := round(100.0 * v_correct / v_total);

  UPDATE exam_attempts SET submitted_at = now(), score = v_score WHERE id = p_attempt_id;

  IF v_attempt.stage = 'pre' THEN
    RETURN jsonb_build_object('stage', 'pre', 'score', v_score, 'correct', v_correct, 'total', v_total);
  END IF;

  v_passed := v_score >= v_course.pass_score;

  INSERT INTO exam_results (name, company, course_code, taken_on, score, result, badge_id)
  VALUES (v_badge.name, v_badge.company, v_course.code, (now() AT TIME ZONE 'Asia/Bangkok')::date, v_score,
          CASE WHEN v_passed THEN 'pass' ELSE 'fail' END, v_badge.id);

  SELECT count(*) INTO v_required FROM courses WHERE required AND active;
  SELECT count(DISTINCT r.course_code) INTO v_passed_required
  FROM exam_results r JOIN courses c ON c.code = r.course_code
  WHERE r.badge_id = v_badge.id AND r.result = 'pass' AND c.required AND c.active;

  IF v_required > 0 THEN
    UPDATE badges SET
      training = 'ผ่าน ' || v_passed_required || '/' || v_required,
      training_status = CASE WHEN v_passed_required >= v_required THEN 'ok' ELSE 'warn' END,
      status = CASE WHEN status = 'pending_training' AND v_passed_required >= v_required THEN 'ready' ELSE status END
    WHERE id = v_badge.id;
  END IF;

  SELECT score INTO v_pre FROM exam_attempts
  WHERE badge_id = v_attempt.badge_id AND course_code = v_attempt.course_code
    AND stage = 'pre' AND submitted_at IS NOT NULL AND started_at < v_attempt.started_at
  ORDER BY started_at DESC
  LIMIT 1;

  RETURN jsonb_build_object(
    'stage', 'post', 'score', v_score, 'passed', v_passed, 'correct', v_correct, 'total', v_total,
    'pass_score', v_course.pass_score, 'pre_score', v_pre
  );
END
$$;

REVOKE ALL ON FUNCTION public.start_exam(TEXT, UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.submit_exam(UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_exam(TEXT, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.submit_exam(UUID, JSONB) TO authenticated;


-- ===== SUPABASE_PHASE23_PERMIT_FORM.sql
-- Phase 23: link each permit to the internal department that requested it, and to the repair/work order
-- number when there is one, so the printed form can match FP-MT-01-72. Safe to re-run.
-- Both columns are optional; older permits stay empty.

ALTER TABLE permits ADD COLUMN IF NOT EXISTS requester_dept TEXT;
ALTER TABLE permits ADD COLUMN IF NOT EXISTS work_order_no TEXT;


-- ===== SUPABASE_PHASE24_REPAIR.sql
-- Phase 24: internal maintenance role, repair requests (แจ้งซ่อม) linked to work permits,
-- and no self-approval of a permit. Safe to re-run.

-- ---------- 1) Maintenance role (ฝ่ายซ่อมบำรุง) ----------

ALTER TABLE profiles DROP CONSTRAINT IF EXISTS profiles_role_check;
ALTER TABLE profiles ADD CONSTRAINT profiles_role_check
  CHECK (role IN ('safety', 'contractor', 'area_owner', 'manager', 'maintenance'));

-- New permissions. Maintenance can raise and handle repairs and request permits, but cannot approve permits.
INSERT INTO role_permissions (role, permission, allowed) VALUES
  ('safety', 'request_repairs', true), ('safety', 'manage_repairs', true),
  ('area_owner', 'request_repairs', true), ('area_owner', 'manage_repairs', true),
  ('manager', 'request_repairs', false), ('manager', 'manage_repairs', false),
  ('contractor', 'request_repairs', false), ('contractor', 'manage_repairs', false)
ON CONFLICT (role, permission) DO NOTHING;

INSERT INTO role_permissions (role, permission, allowed)
SELECT 'maintenance', p.permission, p.permission IN ('request_permits', 'request_repairs', 'manage_repairs')
FROM (SELECT DISTINCT permission FROM role_permissions) p
ON CONFLICT (role, permission) DO NOTHING;

-- Internal staff who may see permits, contractors and badges. Maintenance is added to each list.
CREATE OR REPLACE FUNCTION public.is_internal() RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT my_role() IN ('safety', 'area_owner', 'manager', 'maintenance') $$;

DROP POLICY IF EXISTS profiles_select ON profiles;
CREATE POLICY profiles_select ON profiles FOR SELECT TO authenticated
  USING (id = auth.uid() OR is_internal());

DROP POLICY IF EXISTS contractors_select ON contractors;
CREATE POLICY contractors_select ON contractors FOR SELECT TO authenticated
  USING (is_internal() OR id = my_contractor_id());

DROP POLICY IF EXISTS permits_select ON permits;
CREATE POLICY permits_select ON permits FOR SELECT TO authenticated
  USING (is_internal() OR contractor_id = my_contractor_id());

DROP POLICY IF EXISTS badges_select ON badges;
CREATE POLICY badges_select ON badges FOR SELECT TO authenticated
  USING (is_internal() OR company = my_company());

CREATE OR REPLACE FUNCTION public.can_view_permit(p_permit_id TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM permits p WHERE p.id::text = p_permit_id AND (
      is_internal()
      OR (my_role() = 'contractor' AND p.contractor_id = my_contractor_id())
    )
  )
$$;

CREATE OR REPLACE FUNCTION public.can_attach_to_permit(p_permit_id TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM permits p WHERE p.id::text = p_permit_id AND (
      (my_role() IN ('safety', 'area_owner', 'maintenance') AND (can('request_permits') OR can('manage_permit_status')))
      OR (my_role() = 'contractor' AND p.contractor_id = my_contractor_id() AND can('request_permits'))
    )
  )
$$;

-- admin_set_profile again, so the new role is accepted.
CREATE OR REPLACE FUNCTION public.admin_set_profile(p_user_id UUID, p_full_name TEXT, p_role TEXT, p_contractor_id UUID DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF NOT can('manage_users') THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์กำหนดบทบาทผู้ใช้';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id = p_user_id) THEN
    RAISE EXCEPTION 'ไม่พบบัญชีผู้ใช้';
  END IF;
  IF p_user_id = auth.uid() AND p_role IS DISTINCT FROM 'safety' THEN
    RAISE EXCEPTION 'เปลี่ยนหรือยกเลิกสิทธิ์ของตัวเองไม่ได้';
  END IF;

  IF p_role IS NULL THEN
    UPDATE profiles SET active = false WHERE id = p_user_id;
    RETURN;
  END IF;

  IF p_role NOT IN ('safety', 'contractor', 'area_owner', 'manager', 'maintenance') THEN
    RAISE EXCEPTION 'บทบาทไม่ถูกต้อง';
  END IF;
  IF p_role = 'contractor' AND p_contractor_id IS NULL THEN
    RAISE EXCEPTION 'บัญชีผู้รับเหมาต้องเลือกบริษัท';
  END IF;
  IF coalesce(trim(p_full_name), '') = '' THEN
    RAISE EXCEPTION 'กรุณาใส่ชื่อที่แสดง';
  END IF;

  INSERT INTO profiles (id, full_name, role, contractor_id, active)
  VALUES (p_user_id, trim(p_full_name), p_role, CASE WHEN p_role = 'contractor' THEN p_contractor_id END, true)
  ON CONFLICT (id) DO UPDATE
    SET full_name = EXCLUDED.full_name, role = EXCLUDED.role, contractor_id = EXCLUDED.contractor_id, active = true;
END
$$;

-- ---------- 2) No self-approval ----------
-- The person who opened a permit cannot approve any step of it.

CREATE OR REPLACE FUNCTION public.decide_permit(p_permit_id UUID, p_decision TEXT, p_note TEXT DEFAULT NULL)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_permit permits;
  v_step TEXT;
BEGIN
  IF p_decision NOT IN ('approved', 'rejected') THEN
    RAISE EXCEPTION 'ผลการพิจารณาไม่ถูกต้อง';
  END IF;
  IF NOT can('approve_permits') THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์อนุมัติ Permit';
  END IF;

  SELECT * INTO v_permit FROM permits WHERE id = p_permit_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบ Permit';
  END IF;
  IF v_permit.created_by = auth.uid() THEN
    RAISE EXCEPTION 'ไม่สามารถอนุมัติ Permit ที่ตัวเองเป็นผู้ขอได้';
  END IF;

  v_step := permit_next_step(v_permit);
  IF v_step IS NULL THEN
    RAISE EXCEPTION 'Permit นี้ไม่ได้อยู่ในขั้นตอนรออนุมัติ';
  END IF;
  IF my_role() IS DISTINCT FROM v_step THEN
    RAISE EXCEPTION 'บทบาทของคุณไม่มีสิทธิ์อนุมัติขั้นตอนนี้';
  END IF;

  INSERT INTO permit_approvals (permit_id, step, decision, decided_by, note)
  VALUES (p_permit_id, v_step, p_decision, auth.uid(), p_note);

  IF p_decision = 'rejected' THEN
    UPDATE permits SET status = 'rejected' WHERE id = p_permit_id;
  ELSE
    SELECT * INTO v_permit FROM permits WHERE id = p_permit_id;
    IF permit_next_step(v_permit) IS NULL THEN
      UPDATE permits SET status = 'approved' WHERE id = p_permit_id;
    END IF;
  END IF;

  RETURN (SELECT status FROM permits WHERE id = p_permit_id);
END
$$;

-- ---------- 3) Repair requests (แจ้งซ่อม) ----------

CREATE SEQUENCE IF NOT EXISTS repair_no_seq;

CREATE TABLE IF NOT EXISTS repair_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  request_no TEXT UNIQUE NOT NULL DEFAULT
    ('RP-' || (EXTRACT(YEAR FROM now() AT TIME ZONE 'Asia/Bangkok')::int + 543)
    || '-' || lpad(nextval('repair_no_seq')::text, 4, '0')),
  equipment_no TEXT NOT NULL,
  equipment_name TEXT,
  area TEXT NOT NULL,
  problem TEXT NOT NULL,
  priority TEXT NOT NULL DEFAULT 'ปกติ' CHECK (priority IN ('ด่วน', 'ปกติ')),
  requester_dept TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'new'
    CHECK (status IN ('new', 'in_progress', 'waiting_permit', 'done', 'cancelled')),
  permit_id UUID REFERENCES permits(id) ON DELETE SET NULL,
  requested_by UUID NOT NULL DEFAULT auth.uid() REFERENCES profiles(id),
  requested_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  closed_at TIMESTAMPTZ,
  closed_by UUID REFERENCES profiles(id),
  close_note TEXT
);

-- History of every status change, so the record shows who did what and when.
CREATE TABLE IF NOT EXISTS repair_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  repair_id UUID NOT NULL REFERENCES repair_requests(id) ON DELETE CASCADE,
  status TEXT NOT NULL,
  note TEXT,
  acted_by UUID NOT NULL DEFAULT auth.uid() REFERENCES profiles(id),
  acted_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE repair_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE repair_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON repair_requests, repair_events FROM anon;
GRANT SELECT, INSERT ON repair_requests TO authenticated;
GRANT SELECT ON repair_events TO authenticated;
GRANT USAGE ON SEQUENCE repair_no_seq TO authenticated;
GRANT ALL ON repair_requests, repair_events TO service_role;

DROP POLICY IF EXISTS repair_requests_select ON repair_requests;
CREATE POLICY repair_requests_select ON repair_requests FOR SELECT TO authenticated
  USING (can('request_repairs') OR can('manage_repairs'));
DROP POLICY IF EXISTS repair_requests_insert ON repair_requests;
CREATE POLICY repair_requests_insert ON repair_requests FOR INSERT TO authenticated
  WITH CHECK (can('request_repairs') AND requested_by = auth.uid() AND status = 'new' AND closed_at IS NULL);

DROP POLICY IF EXISTS repair_events_select ON repair_events;
CREATE POLICY repair_events_select ON repair_events FOR SELECT TO authenticated
  USING (can('request_repairs') OR can('manage_repairs'));

-- Every new request starts a history entry.
CREATE OR REPLACE FUNCTION public.log_repair_created() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  INSERT INTO repair_events (repair_id, status, note, acted_by)
  VALUES (NEW.id, 'new', NULL, NEW.requested_by);
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS repair_requests_log_created ON repair_requests;
CREATE TRIGGER repair_requests_log_created AFTER INSERT ON repair_requests
  FOR EACH ROW EXECUTE FUNCTION public.log_repair_created();

-- Moves a repair request forward. A repair can be closed as done only after its linked permit is closed.
CREATE OR REPLACE FUNCTION public.set_repair_status(p_repair_id UUID, p_status TEXT, p_note TEXT DEFAULT NULL, p_permit_id UUID DEFAULT NULL)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_repair repair_requests;
  v_permit_status TEXT;
BEGIN
  IF NOT can('manage_repairs') THEN
    RAISE EXCEPTION 'ไม่มีสิทธิ์จัดการใบแจ้งซ่อม';
  END IF;

  SELECT * INTO v_repair FROM repair_requests WHERE id = p_repair_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ไม่พบใบแจ้งซ่อม';
  END IF;
  IF v_repair.status IN ('done', 'cancelled') THEN
    RAISE EXCEPTION 'ใบแจ้งซ่อมนี้ปิดแล้ว';
  END IF;
  IF p_status NOT IN ('in_progress', 'waiting_permit', 'done', 'cancelled') THEN
    RAISE EXCEPTION 'สถานะไม่ถูกต้อง';
  END IF;
  IF p_status IN ('done', 'cancelled') AND coalesce(trim(p_note), '') = '' THEN
    RAISE EXCEPTION 'กรุณาระบุผลการซ่อม หรือเหตุผลที่ยกเลิก';
  END IF;

  IF p_permit_id IS NOT NULL THEN
    SELECT status INTO v_permit_status FROM permits WHERE id = p_permit_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'ไม่พบ Permit';
    END IF;
  END IF;

  IF p_status = 'done' THEN
    SELECT status INTO v_permit_status FROM permits WHERE id = coalesce(p_permit_id, v_repair.permit_id);
    IF FOUND AND v_permit_status <> 'closed' THEN
      RAISE EXCEPTION 'ต้องปิด Permit ที่เกี่ยวข้องก่อนปิดงานซ่อม';
    END IF;
  END IF;

  UPDATE repair_requests SET
    status = p_status,
    permit_id = coalesce(p_permit_id, permit_id),
    closed_at = CASE WHEN p_status IN ('done', 'cancelled') THEN now() END,
    closed_by = CASE WHEN p_status IN ('done', 'cancelled') THEN auth.uid() END,
    close_note = CASE WHEN p_status IN ('done', 'cancelled') THEN trim(p_note) END
  WHERE id = p_repair_id;

  INSERT INTO repair_events (repair_id, status, note, acted_by)
  VALUES (p_repair_id, p_status, nullif(trim(p_note), ''), auth.uid());

  RETURN p_status;
END
$$;

REVOKE ALL ON FUNCTION public.set_repair_status(UUID, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_repair_status(UUID, TEXT, TEXT, UUID) TO authenticated;

