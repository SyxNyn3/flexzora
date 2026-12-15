-- Regression: company_invites — token invite flow for teammates without
-- accounts (CS-1 item 2). Covers create/list/revoke/accept, expiry,
-- single-use, revocation, email binding, and the role-escalation guard
-- (admin cannot mint an owner invite).
-- Runs under `supabase test db` (pgTAP). Simulates the API role by switching
-- to `authenticated` with a request.jwt.claims sub, exactly as PostgREST does.
BEGIN;
SELECT plan(24);

-- fixtures: owner + admin + staff + invitee + bystander + expired + revoked
INSERT INTO auth.users (id, instance_id, aud, role, email, encrypted_password, raw_user_meta_data, created_at, updated_at)
VALUES
  ('00000000-0000-0000-0000-000000009c01', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'ci-owner@test.local', 'x', '{"full_name":"CI Owner","role":"worker"}'::jsonb, now(), now()),
  ('00000000-0000-0000-0000-000000009c02', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'ci-admin@test.local', 'x', '{"full_name":"CI Admin","role":"worker"}'::jsonb, now(), now()),
  ('00000000-0000-0000-0000-000000009c03', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'ci-staff@test.local', 'x', '{"full_name":"CI Staff","role":"worker"}'::jsonb, now(), now()),
  ('00000000-0000-0000-0000-000000009c04', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'ci-invitee@test.local', 'x', '{"full_name":"CI Invitee","role":"worker"}'::jsonb, now(), now()),
  ('00000000-0000-0000-0000-000000009c05', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'ci-bystander@test.local', 'x', '{"full_name":"CI Bystander","role":"worker"}'::jsonb, now(), now()),
  ('00000000-0000-0000-0000-000000009c06', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'ci-expired@test.local', 'x', '{"full_name":"CI Expired","role":"worker"}'::jsonb, now(), now()),
  ('00000000-0000-0000-0000-000000009c07', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'ci-revoked@test.local', 'x', '{"full_name":"CI Revoked","role":"worker"}'::jsonb, now(), now());

-- company fixture as superuser; the seed trigger writes the owner membership
INSERT INTO companies (name, created_by)
SELECT 'CI Co', id FROM profiles WHERE user_id = '00000000-0000-0000-0000-000000009c01';

-- admin + staff memberships inserted directly (fixture setup, not under test)
INSERT INTO public.company_members (company_id, profile_id, member_role)
SELECT c.id, p.id, v.role
FROM companies c
JOIN (VALUES
  ('00000000-0000-0000-0000-000000009c02'::uuid, 'admin'),
  ('00000000-0000-0000-0000-000000009c03'::uuid, 'staff')
) AS v(uid, role) ON true
JOIN profiles p ON p.user_id = v.uid
WHERE c.name = 'CI Co';

CREATE TEMP TABLE ids ON COMMIT DROP AS
SELECT
  (SELECT id FROM companies WHERE name = 'CI Co') AS company_id,
  (SELECT id FROM profiles WHERE user_id = '00000000-0000-0000-0000-000000009c04') AS invitee_pid;

GRANT SELECT ON ids TO authenticated;

-- become the owner through the API role
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000009c01","role":"authenticated"}', true);

-- 1-2: owner invites a non-user email; it shows as pending in the list
SELECT lives_ok(
  $$ SELECT public.create_company_invite((SELECT company_id FROM ids), 'ci-newhire@test.local', 'staff') $$,
  'owner can invite an email with no account');
SELECT is(
  (SELECT count(*)::int FROM public.list_company_invites((SELECT company_id FROM ids))
    WHERE email = 'ci-newhire@test.local' AND accepted_at IS NULL AND revoked_at IS NULL),
  1, 'new invite is pending in the roster');

-- 3-5: invite the existing-account user, then re-invite — resend must
-- auto-revoke the prior live token so only one usable link exists
SELECT lives_ok(
  $$ SELECT public.create_company_invite((SELECT company_id FROM ids), 'ci-invitee@test.local', 'admin') $$,
  'owner can invite an existing account by email');
SELECT lives_ok(
  $$ SELECT public.create_company_invite((SELECT company_id FROM ids), 'ci-invitee@test.local', 'admin') $$,
  're-inviting the same email succeeds (resend)');
SELECT is(
  (SELECT count(*)::int FROM public.list_company_invites((SELECT company_id FROM ids))
    WHERE email = 'ci-invitee@test.local' AND revoked_at IS NOT NULL),
  1, 'resend auto-revokes the previous pending invite');

-- 6-9: remaining invite fixtures (wrong-email target, expired, revoked)
SELECT lives_ok(
  $$ SELECT public.create_company_invite((SELECT company_id FROM ids), 'ci-third@test.local', 'staff') $$,
  'owner can invite a third email');
SELECT lives_ok(
  $$ SELECT public.create_company_invite((SELECT company_id FROM ids), 'ci-expired@test.local', 'staff') $$,
  'owner can invite the expired-fixture email');
SELECT lives_ok(
  $$ SELECT public.create_company_invite((SELECT company_id FROM ids), 'ci-revoked@test.local', 'staff') $$,
  'owner can invite the revoked-fixture email');
SELECT lives_ok(
  $$ SELECT public.revoke_company_invite((
       SELECT id FROM public.list_company_invites((SELECT company_id FROM ids))
       WHERE email = 'ci-revoked@test.local' LIMIT 1)) $$,
  'owner can revoke a pending invite');

-- 10-12: anon preview — state + company name + unknown-token empty result.
-- Tokens are bearer credentials, so fetch them as superuser for the
-- accept-path assertions below. DISTINCT ON keeps one token per email —
-- pending rows sort first because now() is transaction-constant, so
-- created_at cannot break the tie between the invitee's revoked first
-- invite and live second one.
RESET ROLE;
CREATE TEMP TABLE invite_tokens ON COMMIT DROP AS
SELECT DISTINCT ON (email) email, token
FROM public.company_invites
WHERE email IN ('ci-newhire@test.local', 'ci-invitee@test.local', 'ci-third@test.local',
                'ci-expired@test.local', 'ci-revoked@test.local')
ORDER BY email,
         (revoked_at IS NULL AND accepted_at IS NULL) DESC,
         created_at DESC,
         id DESC;
GRANT SELECT ON invite_tokens TO authenticated;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000009c01","role":"authenticated"}', true);

SELECT is(
  (SELECT state FROM public.get_company_invite((SELECT token FROM invite_tokens WHERE email = 'ci-newhire@test.local'))),
  'pending', 'get_company_invite reports a live invite as pending');
SELECT is(
  (SELECT company_name FROM public.get_company_invite((SELECT token FROM invite_tokens WHERE email = 'ci-newhire@test.local'))),
  'CI Co', 'invite preview names the company');
SELECT is(
  (SELECT count(*)::int FROM public.get_company_invite('bogus-token-that-is-nowhere-near-valid')),
  0, 'unknown token returns an empty result (no enumeration signal)');

-- 13-14: staff cannot invite; admin cannot mint an owner invite
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000009c03","role":"authenticated"}', true);
SELECT throws_ok(
  $$ SELECT public.create_company_invite((SELECT company_id FROM ids), 'ci-x@test.local', 'staff') $$,
  '42501', NULL, 'staff cannot create invites');
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000009c02","role":"authenticated"}', true);
SELECT throws_ok(
  $$ SELECT public.create_company_invite((SELECT company_id FROM ids), 'ci-x@test.local', 'owner') $$,
  '42501', NULL, 'admin cannot invite an owner (role escalation blocked)');
SELECT lives_ok(
  $$ SELECT public.create_company_invite((SELECT company_id FROM ids), 'ci-admin-send@test.local', 'staff') $$,
  'admin can still invite staff');

-- 15-16: non-member cannot list invites or accept one
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000009c05","role":"authenticated"}', true);
SELECT throws_ok(
  $$ SELECT * FROM public.list_company_invites((SELECT company_id FROM ids)) $$,
  '42501', NULL, 'non-member cannot list invites');
SELECT throws_ok(
  $$ SELECT public.accept_company_invite((SELECT token FROM invite_tokens WHERE email = 'ci-third@test.local')) $$,
  '42501', NULL, 'invite bound to a different email cannot be redeemed');

-- 17-19: the invited user accepts — joins with the STORED role, single-use
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000009c04","role":"authenticated"}', true);
SELECT lives_ok(
  $$ SELECT public.accept_company_invite((SELECT token FROM invite_tokens WHERE email = 'ci-invitee@test.local')) $$,
  'invitee can accept their invite');
SELECT is(
  (SELECT m.member_role FROM public.company_members m
    WHERE m.company_id = (SELECT company_id FROM ids) AND m.profile_id = (SELECT invitee_pid FROM ids)),
  'admin', 'invitee joins with the invited role (stored, not caller-chosen)');
SELECT throws_ok(
  $$ SELECT public.accept_company_invite((SELECT token FROM invite_tokens WHERE email = 'ci-invitee@test.local')) $$,
  '22023', NULL, 'reused invite is rejected (single-use)');

-- 20: expired invite — force expiry as superuser, then the invitee accepts
RESET ROLE;
UPDATE public.company_invites SET expires_at = now() - interval '1 day'
WHERE email = 'ci-expired@test.local';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000009c06","role":"authenticated"}', true);
SELECT throws_ok(
  $$ SELECT public.accept_company_invite((SELECT token FROM invite_tokens WHERE email = 'ci-expired@test.local')) $$,
  '22023', NULL, 'expired invite is rejected');

-- 21-22: revoked invite is rejected at accept AND reports revoked on preview
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000009c07","role":"authenticated"}', true);
SELECT throws_ok(
  $$ SELECT public.accept_company_invite((SELECT token FROM invite_tokens WHERE email = 'ci-revoked@test.local')) $$,
  '22023', NULL, 'revoked invite is rejected');
SELECT is(
  (SELECT state FROM public.get_company_invite((SELECT token FROM invite_tokens WHERE email = 'ci-revoked@test.local'))),
  'revoked', 'revoked invite reports revoked state on preview');
SELECT is(
  (SELECT state FROM public.get_company_invite((SELECT token FROM invite_tokens WHERE email = 'ci-expired@test.local'))),
  'expired', 'expired invite reports expired state on preview');

SELECT finish();
ROLLBACK;
