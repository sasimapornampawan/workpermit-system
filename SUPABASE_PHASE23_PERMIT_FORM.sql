-- Phase 23: link each permit to the internal department that requested it, and to the repair/work order
-- number when there is one, so the printed form can match FP-MT-01-72. Safe to re-run.
-- Both columns are optional; older permits stay empty.

ALTER TABLE permits ADD COLUMN IF NOT EXISTS requester_dept TEXT;
ALTER TABLE permits ADD COLUMN IF NOT EXISTS work_order_no TEXT;
