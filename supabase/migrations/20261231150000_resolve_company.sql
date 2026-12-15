-- C1-3 (catalog thin slice, WO Dec 15): resolve_company — match-or-create
-- against the catalog. SECURITY DEFINER so worker-contributed records can
-- be created even though direct INSERT on companies is closed; it writes
-- ONLY the new unclaimed row and never touches membership, powers, or
-- existing company fields (privacy invariant 4).
--
-- Match tiers, evaluated in order:
--   domain    exact sending_domains membership (never adds a domain;
--             C4-2a denylist gates all trust use of domains — an
--             unlisted domain simply falls through to name matching)
--   name      exact normalized_name equality
--   candidate trigram similarity >= 0.6 with compatible region — returns
--             the best candidate WITHOUT creating; caller decides
--   created   inserts an unclaimed record (created_via from caller,
--             trust_tier='unclaimed', created_by = caller)
--
-- Worker-contributed creation is rate-limited to 50/day per profile,
-- separate from the 10-membership cap (design B2).

-- ============================================================================
-- 1. normalize_domain — lowercase bare host: strips scheme, userinfo,
--    path/query/fragment, port, and a leading www. Used only inside the
--    RPC for p_domain; stored sending_domains are expected pre-normalized.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.normalize_domain(p_domain text)
RETURNS text
LANGUAGE sql
IMMUTABLE
STRICT
SET search_path = public, pg_catalog
AS $$
  SELECT NULLIF(
    regexp_replace(                                    -- trailing dot
      regexp_replace(                                  -- leading www.
        regexp_replace(                                -- :port
          regexp_replace(                              -- path/query/fragment
            regexp_replace(                            -- userinfo
              regexp_replace(lower(btrim(p_domain)),   -- scheme
                '^[a-z][a-z0-9+.-]*://', ''),
              '^[^@/]*@', ''),
            '[/?#].*$', ''),
          ':[0-9]+$', ''),
        '^www\.', ''),
      '\.$', ''),
    '');
$$;

REVOKE ALL ON FUNCTION public.normalize_domain(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.normalize_domain(text) TO authenticated;

-- ============================================================================
-- 2. resolve_company
-- ============================================================================

CREATE OR REPLACE FUNCTION public.resolve_company(
  p_name text,
  p_domain text DEFAULT NULL,
  p_city text DEFAULT NULL,
  p_region text DEFAULT NULL,
  p_created_via text DEFAULT 'worker_contribution'
)
RETURNS TABLE (company_id uuid, match_tier text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_catalog
AS $$
DECLARE
  v_domain text;
  v_norm text;
  v_id uuid;
  v_similarity real;
  v_created_today int;
BEGIN
  IF p_name IS NULL OR btrim(p_name) = '' THEN
    RAISE EXCEPTION 'resolve_company: p_name is required' USING ERRCODE = '22023';
  END IF;
  IF p_created_via NOT IN ('company_signup', 'worker_contribution', 'backfill', 'admin_seed') THEN
    RAISE EXCEPTION 'resolve_company: invalid p_created_via' USING ERRCODE = '22023';
  END IF;

  v_domain := public.normalize_domain(p_domain);
  v_norm := public.normalize_company_name(p_name);

  -- Tier 1: exact sending-domain match. Only domains already on a record
  -- count — this never adds a domain to anything.
  IF v_domain IS NOT NULL THEN
    SELECT c.id INTO v_id
    FROM public.companies c
    WHERE v_domain = ANY (c.sending_domains)
    ORDER BY c.created_at
    LIMIT 1;
    IF v_id IS NOT NULL THEN
      company_id := v_id; match_tier := 'domain'; RETURN NEXT; RETURN;
    END IF;
  END IF;

  -- Tier 2: exact normalized-name match.
  IF v_norm IS NOT NULL THEN
    SELECT c.id INTO v_id
    FROM public.companies c
    WHERE c.normalized_name = v_norm
    ORDER BY c.created_at
    LIMIT 1;
    IF v_id IS NOT NULL THEN
      company_id := v_id; match_tier := 'name'; RETURN NEXT; RETURN;
    END IF;
  END IF;

  -- Tier 3: fuzzy candidate — similarity >= 0.6, region-compatible
  -- (explicitly different regions don't candidate-match; either side
  -- null counts as compatible). Returns the candidate, creates nothing.
  IF v_norm IS NOT NULL THEN
    SELECT c.id, extensions.similarity(c.normalized_name, v_norm)
      INTO v_id, v_similarity
    FROM public.companies c
    WHERE c.normalized_name IS NOT NULL
      AND extensions.similarity(c.normalized_name, v_norm) >= 0.6
      AND (c.region IS NULL OR p_region IS NULL
           OR lower(btrim(c.region)) = lower(btrim(p_region)))
    ORDER BY extensions.similarity(c.normalized_name, v_norm) DESC,
             c.created_at
    LIMIT 1;
    IF v_id IS NOT NULL THEN
      company_id := v_id; match_tier := 'candidate'; RETURN NEXT; RETURN;
    END IF;
  END IF;

  -- Tier 4: create unclaimed. Worker-contributed creation is capped at
  -- 50/day per profile (design B2) — separate from the membership cap.
  IF p_created_via = 'worker_contribution' THEN
    SELECT count(*) INTO v_created_today
    FROM public.companies c
    WHERE c.created_by = public.current_profile_id()
      AND c.created_via = 'worker_contribution'
      AND c.created_at > now() - interval '1 day';
    IF v_created_today >= 50 THEN
      RAISE EXCEPTION 'resolve_company: daily company-contribution limit reached (50/day)'
        USING ERRCODE = 'P0001';
    END IF;
  END IF;

  INSERT INTO public.companies (name, city, region, created_via, trust_tier, created_by)
  VALUES (btrim(p_name), nullif(btrim(coalesce(p_city, '')), ''),
          nullif(btrim(coalesce(p_region, '')), ''),
          p_created_via, 'unclaimed', public.current_profile_id())
  RETURNING id INTO v_id;

  company_id := v_id; match_tier := 'created'; RETURN NEXT;
END;
$$;

REVOKE ALL ON FUNCTION public.resolve_company(text, text, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.resolve_company(text, text, text, text, text) TO authenticated;

-- ============================================================================
-- 3. Unclaimed records must confer no powers (privacy invariant 4).
--    companies_seed_owner_member auto-creates an OWNER membership for
--    created_by on every insert — correct for company-created rows, but a
--    worker-contributed unclaimed record would hand the contributor owner
--    powers over a catalog entry. Gate the seed on trust_tier: unclaimed
--    rows never seed membership. claimed/verified rows are unchanged.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.company_members_seed_owner() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, extensions, pg_catalog
AS $$
BEGIN
  IF NEW.created_by IS NOT NULL AND NEW.trust_tier <> 'unclaimed' THEN
    INSERT INTO public.company_members (company_id, profile_id, member_role)
    VALUES (NEW.id, NEW.created_by, 'owner')
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;
