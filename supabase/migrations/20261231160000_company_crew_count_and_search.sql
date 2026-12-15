-- D1 + Item 4 support (catalog thin slice, WO Dec 15):
--   company_crew_count — aggregate "N crew have worked with this company",
--     suppressed server-side below 5 (returns NULL). Count only, never
--     names, never joinable back to worker identities.
--   search_companies  — typeahead for the worker CompanyPicker. Returns
--     ONLY safe catalog fields + the threshold-gated count; no worker-
--     private data can leak through it by construction.
--
-- Invariant 2: neither function reads my_rate_cents or any worker-private
-- column. Invariant 3: counts exist only at >=5.

-- ============================================================================
-- 1. company_crew_count
-- ============================================================================

CREATE OR REPLACE FUNCTION public.company_crew_count(p_company_id uuid)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
  v_count int;
BEGIN
  -- worker_companies is owner-RLS'd; definer read is required for the
  -- aggregate. We count links only — no worker identity leaves this
  -- function.
  SELECT count(*) INTO v_count
  FROM public.worker_companies wc
  WHERE wc.company_id = p_company_id;

  IF v_count < 5 THEN
    RETURN NULL;  -- suppressed below threshold, server-side
  END IF;
  RETURN v_count;
END;
$$;

REVOKE ALL ON FUNCTION public.company_crew_count(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.company_crew_count(uuid) TO authenticated;

-- ============================================================================
-- 2. search_companies — picker typeahead.
--    Match: name ILIKE, normalized_name ILIKE, alias element ILIKE, or
--    sending-domain suffix match. Rank: exact > prefix > substring, then
--    trigram similarity, then crew count (>=5 only — below threshold the
--    count is NULL and sorts as 0, never leaking "almost enough").
-- ============================================================================

CREATE OR REPLACE FUNCTION public.search_companies(
  p_query text,
  p_limit int DEFAULT 8
)
RETURNS TABLE (
  company_id uuid,
  name text,
  city text,
  region text,
  trust_tier text,
  crew_count integer
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions, pg_catalog
AS $$
DECLARE
  v_q text := '%' || replace(btrim(coalesce(p_query, '')), '%', '\%') || '%';
  v_norm text := public.normalize_company_name(p_query);
  v_domain text := public.normalize_domain(p_query);
BEGIN
  RETURN QUERY
  SELECT c.id, c.name, c.city, c.region, c.trust_tier,
         public.company_crew_count(c.id)
  FROM public.companies c
  WHERE c.merged_into_id IS NULL
    AND btrim(coalesce(p_query, '')) <> ''
    AND (
      c.name ILIKE v_q
      OR (v_norm IS NOT NULL AND c.normalized_name ILIKE '%' || v_norm || '%')
      OR EXISTS (
        SELECT 1 FROM unnest(c.aliases) a
        WHERE a ILIKE v_q
      )
      OR (v_domain IS NOT NULL AND EXISTS (
        SELECT 1 FROM unnest(c.sending_domains) d
        WHERE d = v_domain OR d ILIKE '%.' || v_domain
      ))
    )
  ORDER BY
    -- match quality first: exact normalized > name prefix > substring
    CASE
      WHEN v_norm IS NOT NULL AND c.normalized_name = v_norm THEN 0
      WHEN lower(c.name) LIKE lower(btrim(p_query)) || '%' THEN 1
      WHEN c.name ILIKE v_q THEN 2
      ELSE 3
    END,
    extensions.similarity(coalesce(c.normalized_name, ''), coalesce(v_norm, '')) DESC,
    coalesce(public.company_crew_count(c.id), 0) DESC,
    c.name
  LIMIT least(greatest(coalesce(p_limit, 8), 1), 20);
END;
$$;

REVOKE ALL ON FUNCTION public.search_companies(text, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.search_companies(text, int) TO authenticated;
