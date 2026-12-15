-- Catalog thin slice C1-3: resolve_company match-or-create — domain,
-- name, candidate (no create), created (unclaimed), and the 50/day
-- worker-contribution cap. Runs under an authenticated worker session.
BEGIN;
SELECT plan(14);

INSERT INTO auth.users (id, instance_id, aud, role, email, encrypted_password, raw_user_meta_data, created_at, updated_at)
VALUES
  ('00000000-0000-0000-0000-00000000e201', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'rc-owner@test.local', 'x', '{"full_name":"RC Owner","role":"worker"}'::jsonb, now(), now()),
  ('00000000-0000-0000-0000-00000000e202', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'rc-other@test.local', 'x', '{"full_name":"RC Other","role":"worker"}'::jsonb, now(), now());

CREATE TEMP TABLE rids ON COMMIT DROP AS
SELECT
  (SELECT id FROM profiles WHERE user_id = '00000000-0000-0000-0000-00000000e201') AS pid,
  (SELECT id FROM profiles WHERE user_id = '00000000-0000-0000-0000-00000000e202') AS other_pid;
GRANT SELECT ON rids TO authenticated;

-- Catalog fixtures (as postgres).
INSERT INTO companies (id, name, created_by, region, sending_domains)
SELECT '00000000-0000-0000-0000-00000000f201', 'Rhino Staging', pid, 'NC', '{}' FROM rids;
INSERT INTO companies (id, name, created_by, sending_domains)
SELECT '00000000-0000-0000-0000-00000000f202', 'Domain Repo', pid, '{mail.domainrepo.test}' FROM rids;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-00000000e201","role":"authenticated"}', true);

-- name tier: 'Rhino Staging LLC' normalizes to the existing record.
SELECT is(
  (SELECT match_tier FROM resolve_company('Rhino Staging LLC')),
  'name', 'legal-suffix variant resolves at name tier');
SELECT is(
  (SELECT company_id FROM resolve_company('Rhino Staging LLC')),
  '00000000-0000-0000-0000-00000000f201'::uuid, 'name tier returns existing id');

-- domain tier: URL input normalizes to the stored domain.
SELECT is(
  (SELECT match_tier FROM resolve_company('Anything', 'https://www.mail.domainrepo.test/inbox')),
  'domain', 'domain tier beats name tier');

-- candidate tier: typo similarity >= 0.6, region-compatible, NO create.
SELECT is(
  (SELECT match_tier FROM resolve_company('Rhino Stageing', null, null, 'NC')),
  'candidate', 'typo resolves as candidate');
SELECT is(
  (SELECT company_id FROM resolve_company('Rhino Stageing', null, null, 'NC')),
  '00000000-0000-0000-0000-00000000f201'::uuid, 'candidate returns best match');
SELECT is(
  (SELECT count(*)::int FROM companies WHERE name = 'Rhino Stageing'),
  0, 'candidate creates nothing');

-- region-incompatible candidate does NOT match (falls through to create).
SELECT is(
  (SELECT match_tier FROM resolve_company('Rhino Stageing', null, null, 'WA')),
  'created', 'different region skips candidate tier');

-- created tier: brand-new name -> unclaimed worker_contribution row.
SELECT is(
  (SELECT match_tier FROM resolve_company('Totally New Co', null, 'Ashville', 'NC')),
  'created', 'new name creates');
SELECT is(
  (SELECT trust_tier FROM companies WHERE name = 'Totally New Co'),
  'unclaimed', 'created record is unclaimed');
SELECT is(
  (SELECT created_via FROM companies WHERE name = 'Totally New Co'),
  'worker_contribution', 'created_via from caller context');
SELECT is(
  (SELECT count(*)::int FROM company_members cm
    JOIN companies c ON c.id = cm.company_id WHERE c.name = 'Totally New Co'),
  0, 'created record grants no membership (invariant 4)');

-- missing name rejected.
SELECT throws_ok(
  $$SELECT * FROM resolve_company('   ')$$,
  '22023', NULL, 'blank name rejected');

-- Daily contribution cap: the caller already has 2 worker_contribution
-- rows from the create-tier tests above, so 48 fixture rows reach the
-- 50/day ceiling and the next create must fail.
RESET ROLE;
INSERT INTO companies (name, created_by, created_via, trust_tier, created_at)
SELECT 'Cap Co ' || g, pid, 'worker_contribution', 'unclaimed', now()
FROM rids, generate_series(1, 48) g;
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT * FROM resolve_company('One Too Many Co')$$,
  'P0001', NULL, 'daily contribution cap enforced');

-- anon cannot execute.
RESET ROLE;
SET LOCAL ROLE anon;
SELECT throws_ok(
  $$SELECT * FROM resolve_company('X')$$,
  '42501', NULL, 'anon cannot execute resolve_company');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
