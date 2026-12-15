-- Company invites: owner/admin invites a teammate who may NOT have a
-- Flexzora account yet (CS-1 item 2).
--
-- Until now add_company_member only resolved existing profiles and errored
-- on unknown emails, so real company onboarding stalled at the first hire.
-- This adds a token-based invite lane:
--
--   company_invites         — pending/accepted/revoked invite rows. The
--                             table is RLS-enabled with NO policies and no
--                             API-role grants: every read/write goes through
--                             the SECURITY DEFINER RPCs below, which enforce
--                             membership, role, expiry, single-use, and
--                             revocation server-side.
--   create_company_invite   — owner/admin mints an invite (auto-revokes any
--                             prior pending invite for the same email so a
--                             resend can't stack live tokens).
--   list_company_invites    — owner/admin reads invite state. The token is
--                             deliberately NOT returned: it's a bearer
--                             credential and the resend path re-reads it
--                             server-side via the edge function.
--   revoke_company_invite   — owner/admin kills a pending invite.
--   get_company_invite      — anon-callable preview for the /invite/:token
--                             landing page. Token is 192-bit random so
--                             enumeration is infeasible; returns only
--                             display fields + state, never internals.
--   accept_company_invite   — authenticated invitee redeems the token. The
--                             member_role written to company_members comes
--                             from the STORED invite — the caller cannot
--                             escalate it — and the auth email must match
--                             the invited email so a forwarded link can't
--                             be redeemed by a different account.
--
-- Role rule: owner may invite owner/admin/staff; admin may invite
-- admin/staff only (an admin cannot mint an owner — that's escalation).

-- ============================================================================
-- 1. Table
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.company_invites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  email text NOT NULL,
  member_role text NOT NULL CHECK (member_role IN ('owner', 'admin', 'staff')),
  -- Bearer token in the emailed link. Two v4 UUIDs concatenated and
  -- truncated = 192 bits of CSPRNG output, hex-encoded (48 chars).
  -- gen_random_uuid() is pg_catalog built-in — no extension dependency.
  token text NOT NULL UNIQUE DEFAULT substr(
    replace(gen_random_uuid()::text, '-', '') ||
    replace(gen_random_uuid()::text, '-', ''), 1, 48),
  invited_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  expires_at timestamptz NOT NULL DEFAULT (now() + interval '14 days'),
  accepted_at timestamptz,
  accepted_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  revoked_at timestamptz,
  revoked_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS company_invites_company_idx
  ON public.company_invites (company_id, created_at DESC);
CREATE INDEX IF NOT EXISTS company_invites_email_idx
  ON public.company_invites (lower(email));

ALTER TABLE public.company_invites ENABLE ROW LEVEL SECURITY;
-- No policies + no grants: RPC-only surface.
REVOKE ALL ON public.company_invites FROM PUBLIC, anon, authenticated;

-- ============================================================================
-- 2. create_company_invite — owner/admin mints an invite
-- ============================================================================

CREATE OR REPLACE FUNCTION public.create_company_invite(
  p_company_id uuid,
  p_email text,
  p_member_role text DEFAULT 'staff'
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, extensions, pg_catalog
AS $$
DECLARE
  v_caller uuid;
  v_caller_role text;
  v_role text := lower(btrim(COALESCE(p_member_role, 'staff')));
  v_email text := lower(btrim(COALESCE(p_email, '')));
  v_invite_id uuid;
  v_pending int;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '42501';
  END IF;
  v_caller := public.current_profile_id();
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'No profile found for this account' USING ERRCODE = '42501';
  END IF;

  v_caller_role := public.my_company_role(p_company_id);
  IF v_caller_role IS NULL THEN
    RAISE EXCEPTION 'Not a member of this company' USING ERRCODE = '42501';
  END IF;
  IF v_caller_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only owners and admins can invite members' USING ERRCODE = '42501';
  END IF;

  IF v_role NOT IN ('owner', 'admin', 'staff') THEN
    RAISE EXCEPTION 'Invalid member role: %', p_member_role USING ERRCODE = '22023';
  END IF;
  -- Escalation guard: only an owner can invite another owner. An admin
  -- minting an owner invite would let them create a peer with full control.
  IF v_role = 'owner' AND v_caller_role <> 'owner' THEN
    RAISE EXCEPTION 'Only an owner can invite another owner' USING ERRCODE = '42501';
  END IF;
  IF v_email = '' OR v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    RAISE EXCEPTION 'A valid email is required' USING ERRCODE = '22023';
  END IF;

  -- If the email already belongs to a member, an invite is pointless —
  -- point the admin at the direct add path instead.
  IF EXISTS (
    SELECT 1 FROM public.profiles p
    JOIN public.company_members m ON m.profile_id = p.id
    WHERE m.company_id = p_company_id AND lower(p.email) = v_email
  ) THEN
    RAISE EXCEPTION 'That person is already a member of this company' USING ERRCODE = '22023';
  END IF;

  -- Pending-invite ceiling: each invite can trigger an email send, so cap
  -- live invites per company (mirrors the 50-member cap's intent).
  SELECT count(*) INTO v_pending
  FROM public.company_invites i
  WHERE i.company_id = p_company_id
    AND i.accepted_at IS NULL AND i.revoked_at IS NULL AND i.expires_at > now();
  IF v_pending >= 50 THEN
    RAISE EXCEPTION 'This company has too many pending invites (50) — revoke some first' USING ERRCODE = '42501';
  END IF;

  -- Resend semantics: a fresh invite supersedes any still-live invite for
  -- the same email so at most one usable token exists per person.
  UPDATE public.company_invites i
  SET revoked_at = now(), revoked_by = v_caller
  WHERE i.company_id = p_company_id
    AND lower(i.email) = v_email
    AND i.accepted_at IS NULL AND i.revoked_at IS NULL;

  INSERT INTO public.company_invites (company_id, email, member_role, invited_by)
  VALUES (p_company_id, v_email, v_role, v_caller)
  RETURNING id INTO v_invite_id;

  RETURN v_invite_id;
END $$;

REVOKE EXECUTE ON FUNCTION public.create_company_invite(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_company_invite(uuid, text, text) TO authenticated;

-- ============================================================================
-- 3. list_company_invites — owner/admin reads invite state (no tokens)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.list_company_invites(p_company_id uuid)
RETURNS TABLE (
  id uuid,
  email text,
  member_role text,
  expires_at timestamptz,
  accepted_at timestamptz,
  revoked_at timestamptz,
  created_at timestamptz
)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, extensions, pg_catalog
AS $$
DECLARE
  v_caller_role text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '42501';
  END IF;
  IF public.current_profile_id() IS NULL THEN
    RAISE EXCEPTION 'No profile found for this account' USING ERRCODE = '42501';
  END IF;
  v_caller_role := public.my_company_role(p_company_id);
  IF v_caller_role IS NULL THEN
    RAISE EXCEPTION 'Not a member of this company' USING ERRCODE = '42501';
  END IF;
  IF v_caller_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only owners and admins can view invites' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT i.id, i.email, i.member_role, i.expires_at,
         i.accepted_at, i.revoked_at, i.created_at
  FROM public.company_invites i
  WHERE i.company_id = p_company_id
  ORDER BY i.created_at DESC
  LIMIT 100;
END $$;

REVOKE EXECUTE ON FUNCTION public.list_company_invites(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_company_invites(uuid) TO authenticated;

-- ============================================================================
-- 4. revoke_company_invite — owner/admin kills a pending invite
-- ============================================================================

CREATE OR REPLACE FUNCTION public.revoke_company_invite(p_invite_id uuid)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, extensions, pg_catalog
AS $$
DECLARE
  v_caller uuid;
  v_caller_role text;
  v_company_id uuid;
  v_accepted timestamptz;
  v_revoked timestamptz;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '42501';
  END IF;
  v_caller := public.current_profile_id();
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'No profile found for this account' USING ERRCODE = '42501';
  END IF;

  SELECT i.company_id, i.accepted_at, i.revoked_at
    INTO v_company_id, v_accepted, v_revoked
  FROM public.company_invites i WHERE i.id = p_invite_id;
  IF v_company_id IS NULL THEN
    RAISE EXCEPTION 'Invite not found' USING ERRCODE = '22023';
  END IF;
  IF v_accepted IS NOT NULL THEN
    RAISE EXCEPTION 'That invite was already accepted' USING ERRCODE = '22023';
  END IF;
  IF v_revoked IS NOT NULL THEN
    RAISE EXCEPTION 'That invite was already revoked' USING ERRCODE = '22023';
  END IF;

  v_caller_role := public.my_company_role(v_company_id);
  IF v_caller_role IS NULL THEN
    RAISE EXCEPTION 'Not a member of this company' USING ERRCODE = '42501';
  END IF;
  IF v_caller_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only owners and admins can revoke invites' USING ERRCODE = '42501';
  END IF;

  UPDATE public.company_invites i
  SET revoked_at = now(), revoked_by = v_caller
  WHERE i.id = p_invite_id;
END $$;

REVOKE EXECUTE ON FUNCTION public.revoke_company_invite(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.revoke_company_invite(uuid) TO authenticated;

-- ============================================================================
-- 5. get_company_invite — anon preview for the /invite/:token page
-- ============================================================================
-- Returns display fields + a coarse state only. The token itself is the
-- capability; a 192-bit random value makes enumeration infeasible, and the
-- payload reveals nothing an invitee doesn't already need to see.

CREATE OR REPLACE FUNCTION public.get_company_invite(p_token text)
RETURNS TABLE (
  company_name text,
  invited_email text,
  member_role text,
  expires_at timestamptz,
  state text
)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, extensions, pg_catalog
AS $$
DECLARE
  v_company_id uuid;
  v_email text;
  v_role text;
  v_expires timestamptz;
  v_accepted timestamptz;
  v_revoked timestamptz;
BEGIN
  IF p_token IS NULL OR length(p_token) < 20 THEN
    RETURN; -- malformed token → empty result, same as unknown
  END IF;

  SELECT i.company_id, i.email, i.member_role, i.expires_at,
         i.accepted_at, i.revoked_at
    INTO v_company_id, v_email, v_role, v_expires, v_accepted, v_revoked
  FROM public.company_invites i WHERE i.token = p_token;
  IF v_company_id IS NULL THEN
    RETURN;
  END IF;

  RETURN QUERY
  SELECT c.name,
         v_email,
         v_role,
         v_expires,
         CASE
           WHEN v_revoked IS NOT NULL THEN 'revoked'
           WHEN v_accepted IS NOT NULL THEN 'used'
           WHEN v_expires <= now() THEN 'expired'
           ELSE 'pending'
         END
  FROM public.companies c
  WHERE c.id = v_company_id;
END $$;

REVOKE EXECUTE ON FUNCTION public.get_company_invite(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_company_invite(text) TO anon, authenticated;

-- ============================================================================
-- 6. accept_company_invite — invitee redeems the token post-auth
-- ============================================================================

CREATE OR REPLACE FUNCTION public.accept_company_invite(p_token text)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, extensions, pg_catalog
AS $$
DECLARE
  v_caller uuid;
  v_email text;
  v_invite_id uuid;
  v_company_id uuid;
  v_invite_email text;
  v_role text;
  v_expires timestamptz;
  v_accepted timestamptz;
  v_revoked timestamptz;
  v_member_count int;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '42501';
  END IF;
  v_caller := public.current_profile_id();
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'No profile found for this account' USING ERRCODE = '42501';
  END IF;
  SELECT lower(p.email) INTO v_email FROM public.profiles p WHERE p.id = v_caller;
  IF v_email IS NULL THEN
    RAISE EXCEPTION 'No email on this account' USING ERRCODE = '42501';
  END IF;

  -- Lock the row so two simultaneous accepts can't both pass the checks.
  SELECT i.id, i.company_id, i.email, i.member_role, i.expires_at,
         i.accepted_at, i.revoked_at
    INTO v_invite_id, v_company_id, v_invite_email, v_role, v_expires,
         v_accepted, v_revoked
  FROM public.company_invites i
  WHERE i.token = p_token
  FOR UPDATE;

  IF v_invite_id IS NULL THEN
    RAISE EXCEPTION 'This invite link is not valid' USING ERRCODE = '22023';
  END IF;
  IF v_revoked IS NOT NULL THEN
    RAISE EXCEPTION 'This invite was revoked — ask the company for a new one' USING ERRCODE = '22023';
  END IF;
  IF v_accepted IS NOT NULL THEN
    RAISE EXCEPTION 'This invite has already been used' USING ERRCODE = '22023';
  END IF;
  IF v_expires <= now() THEN
    RAISE EXCEPTION 'This invite has expired — ask the company for a new one' USING ERRCODE = '22023';
  END IF;
  IF lower(v_invite_email) <> v_email THEN
    RAISE EXCEPTION 'This invite was sent to a different email address — sign in with the invited account' USING ERRCODE = '42501';
  END IF;

  -- Already a member (e.g. they were added directly after being invited):
  -- treat accept as a no-op success so the link doesn't strand them.
  IF NOT EXISTS (
    SELECT 1 FROM public.company_members m
    WHERE m.company_id = v_company_id AND m.profile_id = v_caller
  ) THEN
    SELECT count(*) INTO v_member_count
    FROM public.company_members m WHERE m.company_id = v_company_id;
    IF v_member_count >= 50 THEN
      RAISE EXCEPTION 'This company has reached the member limit (50)' USING ERRCODE = '42501';
    END IF;
    INSERT INTO public.company_members (company_id, profile_id, member_role)
    VALUES (v_company_id, v_caller, v_role);
  END IF;

  UPDATE public.company_invites i
  SET accepted_at = now(), accepted_by = v_caller
  WHERE i.id = v_invite_id;

  RETURN v_company_id;
END $$;

REVOKE EXECUTE ON FUNCTION public.accept_company_invite(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_company_invite(text) TO authenticated;
