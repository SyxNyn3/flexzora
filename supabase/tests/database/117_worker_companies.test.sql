-- Catalog thin slice C1-2: worker_companies — owner-only RLS for ALL
-- operations (privacy invariant 1), unique link, work_records FK seam,
-- and the my_rate_cents owner-only posture (invariant 2).
BEGIN;
SELECT plan(13);

INSERT INTO auth.users (id, instance_id, aud, role, email, encrypted_password, raw_user_meta_data, created_at, updated_at)
VALUES
  ('00000000-0000-0000-0000-00000000d101', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'wc-owner@test.local', 'x', '{"full_name":"WC Owner","role":"worker"}'::jsonb, now(), now()),
  ('00000000-0000-0000-0000-00000000d102', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'wc-other@test.local', 'x', '{"full_name":"WC Other","role":"worker"}'::jsonb, now(), now()),
  ('00000000-0000-0000-0000-00000000d103', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'wc-member@test.local', 'x', '{"full_name":"WC Member","role":"worker"}'::jsonb, now(), now());

CREATE TEMP TABLE wids ON COMMIT DROP AS
SELECT
  (SELECT id FROM profiles WHERE user_id = '00000000-0000-0000-0000-00000000d101') AS owner_pid,
  (SELECT id FROM profiles WHERE user_id = '00000000-0000-0000-0000-00000000d102') AS other_pid,
  (SELECT id FROM profiles WHERE user_id = '00000000-0000-0000-0000-00000000d103') AS member_pid;
GRANT SELECT ON wids TO authenticated;

-- Fixtures as postgres: a company the "member" profile belongs to (staff),
-- plus the owner's private link row.
INSERT INTO companies (id, name, created_by)
SELECT '00000000-0000-0000-0000-00000000e101', 'WC Target Co', owner_pid FROM wids;
INSERT INTO company_members (company_id, profile_id, member_role)
SELECT '00000000-0000-0000-0000-00000000e101', member_pid, 'staff' FROM wids;

INSERT INTO worker_companies (worker_id, company_id, my_rate_cents, source)
SELECT owner_pid, '00000000-0000-0000-0000-00000000e101', 7500, 'signup' FROM wids;

-- Schema shape.
SELECT has_table('public', 'worker_companies', 'worker_companies exists');
SELECT col_type_is('public', 'worker_companies', 'my_rate_cents', 'bigint', 'my_rate_cents is bigint');
SELECT col_default_is('public', 'worker_companies', 'relationship', 'works_for', 'relationship default');

-- FK seam closed (pgTAP has_fk has no 4-arg constraint-name form — assert
-- via the catalog instead).
SELECT ok(
  EXISTS (SELECT 1 FROM pg_constraint
          WHERE conname = 'work_records_worker_company_id_fkey'
            AND conrelid = 'public.work_records'::regclass),
  'work_records.worker_company_id FK exists');

-- Owner session.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-00000000d101","role":"authenticated"}', true);

SELECT is(
  (SELECT count(*)::int FROM worker_companies),
  1, 'owner reads own link row');
SELECT is(
  (SELECT my_rate_cents FROM worker_companies LIMIT 1),
  7500::bigint, 'owner reads own my_rate_cents');
SELECT lives_ok(
  $$UPDATE worker_companies SET notes = 'call before load-in'
    WHERE worker_id = (SELECT owner_pid FROM wids)$$,
  'owner can update own link');
SELECT throws_ok(
  $$INSERT INTO worker_companies (worker_id, company_id)
    SELECT owner_pid, '00000000-0000-0000-0000-00000000e101' FROM wids$$,
  '23505', NULL, 'duplicate (worker_id, company_id) link rejected');
SELECT throws_ok(
  $$INSERT INTO worker_companies (worker_id, company_id)
    SELECT other_pid, '00000000-0000-0000-0000-00000000e101' FROM wids$$,
  '42501', NULL, 'cannot insert a link for another worker');

-- Other worker sees zero rows — SELECT, and writes are invisible too.
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-00000000d102","role":"authenticated"}', true);
SELECT is(
  (SELECT count(*)::int FROM worker_companies),
  0, 'other worker reads zero rows (invariant 1)');
SELECT is(
  (SELECT my_rate_cents FROM worker_companies LIMIT 1),
  NULL::bigint, 'other worker cannot read my_rate_cents (invariant 2)');

-- Company member (staff of the linked company) also sees zero rows —
-- company-side read of worker links does not exist.
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-00000000d103","role":"authenticated"}', true);
SELECT is(
  (SELECT count(*)::int FROM worker_companies),
  0, 'company member reads zero rows (invariant 1)');

RESET ROLE;

-- FK behavior: deleting the link nulls work_records.worker_company_id,
-- never deletes work history.
INSERT INTO work_records (worker_id, source, worker_company_id, title, starts_at, ends_at)
SELECT owner_pid, 'manual',
       (SELECT id FROM worker_companies WHERE worker_id = owner_pid),
       'FK seam check', '2027-04-01 08:00+00', '2027-04-01 16:00+00'
FROM wids;
DELETE FROM worker_companies WHERE worker_id = (SELECT owner_pid FROM wids);
SELECT is(
  (SELECT worker_company_id FROM work_records WHERE title = 'FK seam check'),
  NULL::uuid, 'link delete SET NULLs work_records.worker_company_id');
SELECT is(
  (SELECT count(*)::int FROM work_records WHERE title = 'FK seam check'),
  1, 'work record survives link delete');

SELECT * FROM finish();
ROLLBACK;
