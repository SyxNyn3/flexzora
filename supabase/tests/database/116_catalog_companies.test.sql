-- Catalog thin slice C1-1: companies catalog columns, checks, indexes,
-- and the generated normalized_name.
BEGIN;
SELECT plan(21);

-- Columns exist with the specified defaults/checks.
SELECT has_column('public', 'companies', 'normalized_name', 'normalized_name exists');
SELECT has_column('public', 'companies', 'aliases', 'aliases exists');
SELECT has_column('public', 'companies', 'sending_domains', 'sending_domains exists');
SELECT has_column('public', 'companies', 'city', 'city exists');
SELECT has_column('public', 'companies', 'region', 'region exists');
SELECT has_column('public', 'companies', 'pay_practices', 'pay_practices exists');
SELECT has_column('public', 'companies', 'trust_tier', 'trust_tier exists');
SELECT has_column('public', 'companies', 'created_via', 'created_via exists');
SELECT has_column('public', 'companies', 'merged_into_id', 'merged_into_id exists');

SELECT has_index('public', 'companies', 'companies_normalized_name_trgm', 'trigram index on normalized_name');
SELECT has_index('public', 'companies', 'companies_aliases_gin', 'GIN index on aliases');
SELECT has_index('public', 'companies', 'companies_sending_domains_gin', 'GIN index on sending_domains');

-- Fixtures (as postgres, RLS bypassed).
INSERT INTO auth.users (id, instance_id, aud, role, email, encrypted_password, raw_user_meta_data, created_at, updated_at)
VALUES ('00000000-0000-0000-0000-00000000c101', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
        'cat-owner@test.local', 'x', '{}'::jsonb, now(), now());
CREATE TEMP TABLE cids ON COMMIT DROP AS
SELECT (SELECT id FROM profiles WHERE user_id = '00000000-0000-0000-0000-00000000c101') AS pid;
GRANT SELECT ON cids TO authenticated;

INSERT INTO companies (name, created_by) VALUES ('Rhino Staging LLC', (SELECT pid FROM cids));
INSERT INTO companies (name, created_by, trust_tier, created_via)
VALUES ('Domain Repo', (SELECT pid FROM cids), 'unclaimed', 'worker_contribution');

-- Generated normalized_name: punctuation + legal suffix stripped.
SELECT is(
  (SELECT normalized_name FROM companies WHERE name = 'Rhino Staging LLC'),
  'rhino staging',
  'normalized_name strips punctuation and legal suffix');

-- Defaults on a plain insert.
SELECT is(
  (SELECT trust_tier FROM companies WHERE name = 'Rhino Staging LLC'),
  'claimed', 'trust_tier defaults to claimed');
SELECT is(
  (SELECT created_via FROM companies WHERE name = 'Rhino Staging LLC'),
  'company_signup', 'created_via defaults to company_signup');

-- Check constraints reject invalid values. Run as the migration role
-- (postgres): authenticated has no INSERT grant on companies at all —
-- creation goes through create_company()/resolve_company() — so an
-- authenticated insert would fail on privilege (42501) before the CHECK
-- ever evaluates.
SELECT throws_ok(
  $$INSERT INTO companies (name, created_by, trust_tier) SELECT 'Bad Tier Co', pid, 'gold' FROM cids$$,
  '23514', NULL, 'invalid trust_tier rejected');
SELECT throws_ok(
  $$INSERT INTO companies (name, created_by, created_via) SELECT 'Bad Via Co', pid, 'telepathy' FROM cids$$,
  '23514', NULL, 'invalid created_via rejected');

-- normalize_company_name unit checks.
SELECT is(public.normalize_company_name('Foo-Bar, LLC.'), 'foo bar', 'normalize: punct + suffix');
SELECT is(public.normalize_company_name('Acme Co'), 'acme', 'normalize: co suffix');
SELECT is(public.normalize_company_name('Taco Shop'), 'taco shop', 'normalize: no false suffix strip');
SELECT is(public.normalize_company_name('  Rhino   Staging  '), 'rhino staging', 'normalize: whitespace');

SELECT * FROM finish();
ROLLBACK;
