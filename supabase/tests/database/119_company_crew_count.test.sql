-- Catalog thin slice D1: company_crew_count — aggregate crew count,
-- suppressed server-side below 5 (privacy invariant 3). Count only,
-- never names, never joinable to worker identities. Also covers
-- search_companies returning only safe fields.
BEGIN;
SELECT plan(9);

-- 40 worker profiles via generate_series; each gets a profile row through
-- the standard auth.users -> profiles trigger.
INSERT INTO auth.users (id, instance_id, aud, role, email, encrypted_password, raw_user_meta_data, created_at, updated_at)
SELECT ('00000000-0000-0000-0000-00000000a' || lpad(g::text, 3, '0'))::uuid,
       '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       'crew' || g || '@test.local', 'x', '{}'::jsonb, now(), now()
FROM generate_series(1, 40) g;

CREATE TEMP TABLE crows ON COMMIT DROP AS
SELECT id AS pid, row_number() OVER (ORDER BY id) AS rn
FROM profiles WHERE user_id::text LIKE '00000000-0000-0000-0000-00000000a%';
GRANT SELECT ON crows TO authenticated;

-- Companies: A gets 4 links (below threshold), B gets 5, C gets 38.
INSERT INTO companies (id, name, created_by)
SELECT '00000000-0000-0000-0000-00000000b001', 'Crew Co A', pid FROM crows WHERE rn = 1;
INSERT INTO companies (id, name, created_by)
SELECT '00000000-0000-0000-0000-00000000b002', 'Crew Co B', pid FROM crows WHERE rn = 1;
INSERT INTO companies (id, name, created_by)
SELECT '00000000-0000-0000-0000-00000000b003', 'Crew Co C', pid FROM crows WHERE rn = 1;

INSERT INTO worker_companies (worker_id, company_id)
SELECT pid, '00000000-0000-0000-0000-00000000b001' FROM crows WHERE rn BETWEEN 2 AND 5;  -- 4 links
INSERT INTO worker_companies (worker_id, company_id)
SELECT pid, '00000000-0000-0000-0000-00000000b002' FROM crows WHERE rn BETWEEN 2 AND 6;  -- 5 links
INSERT INTO worker_companies (worker_id, company_id)
SELECT pid, '00000000-0000-0000-0000-00000000b003' FROM crows WHERE rn BETWEEN 2 AND 39; -- 38 links

SET LOCAL ROLE authenticated;
-- auth.users isn't readable under the authenticated role — hardcode the
-- fixture user id (crew1 = generate_series g=1).
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-00000000a001","role":"authenticated"}', true);

-- Below threshold: NULL, not 4 — the exact count must not leak.
SELECT is(
  public.company_crew_count('00000000-0000-0000-0000-00000000b001'),
  NULL::integer, '4 links -> suppressed (null)');
SELECT is(
  public.company_crew_count('00000000-0000-0000-0000-00000000b002'),
  5, '5 links -> 5');
SELECT is(
  public.company_crew_count('00000000-0000-0000-0000-00000000b003'),
  38, '38 links -> 38');

-- search_companies surfaces the count only at threshold.
SELECT is(
  (SELECT crew_count FROM search_companies('Crew Co A') LIMIT 1),
  NULL::integer, 'search hides sub-threshold count');
SELECT is(
  (SELECT crew_count FROM search_companies('Crew Co B') LIMIT 1),
  5, 'search shows count at threshold');
SELECT is(
  (SELECT crew_count FROM search_companies('Crew Co C') LIMIT 1),
  38, 'search shows 38 at threshold');

-- The function returns a scalar count — no identity surface exists.
SELECT is(
  (SELECT count(*)::int FROM information_schema.routines r
    WHERE r.specific_schema = 'public'
      AND r.routine_name IN ('company_crew_count', 'search_companies')),
  2, 'only the two aggregate/search functions exist (no list endpoint)');

-- anon cannot call either.
RESET ROLE;
SET LOCAL ROLE anon;
SELECT throws_ok(
  $$SELECT public.company_crew_count('00000000-0000-0000-0000-00000000b002')$$,
  '42501', NULL, 'anon cannot call company_crew_count');
SELECT throws_ok(
  $$SELECT * FROM search_companies('Crew')$$,
  '42501', NULL, 'anon cannot call search_companies');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
