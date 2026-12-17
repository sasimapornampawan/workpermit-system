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
