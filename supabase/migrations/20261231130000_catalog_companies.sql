-- C1-1 (catalog thin slice, WO Dec 15): companies gains catalog/trust
-- columns. Additive only — no existing column, policy, or create_company
-- behavior changes.
--
-- normalized_name is a GENERATED column so it can never drift from name
-- (the WO's "backfill" requirement is satisfied for every existing row at
-- creation time, and renames stay consistent without a sync trigger).
-- The normalize function strips punctuation, legal suffixes, and
-- collapses whitespace — lowercase throughout.

-- ============================================================================
-- 1. normalize_company_name — immutable, used by the generated column and
--    by resolve_company (Item 3) to normalize caller input identically.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.normalize_company_name(p_name text)
RETURNS text
LANGUAGE sql
IMMUTABLE
STRICT
SET search_path = public, pg_catalog
AS $$
  SELECT NULLIF(btrim(regexp_replace(btrim(regexp_replace(
      regexp_replace(lower(p_name), '[^a-z0-9]+', ' ', 'g'), -- punct -> space
      '\s+', ' ', 'g'                                          -- collapse ws
    )), '\s+(llc|inc|co|corp|ltd|llp|pllc|pc)$', '')), '');
$$;

REVOKE ALL ON FUNCTION public.normalize_company_name(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.normalize_company_name(text) TO authenticated;

-- ============================================================================
-- 2. New columns
-- ============================================================================

ALTER TABLE public.companies
  ADD COLUMN IF NOT EXISTS normalized_name text
    GENERATED ALWAYS AS (public.normalize_company_name(name)) STORED,
  ADD COLUMN IF NOT EXISTS aliases text[] NOT NULL DEFAULT '{}',
  ADD COLUMN IF NOT EXISTS sending_domains text[] NOT NULL DEFAULT '{}',
  ADD COLUMN IF NOT EXISTS city text,
  ADD COLUMN IF NOT EXISTS region text,
  ADD COLUMN IF NOT EXISTS pay_practices jsonb NOT NULL DEFAULT '{}'::jsonb,
  ADD COLUMN IF NOT EXISTS trust_tier text NOT NULL DEFAULT 'claimed'
    CHECK (trust_tier IN ('unclaimed', 'claimed', 'verified')),
  ADD COLUMN IF NOT EXISTS created_via text NOT NULL DEFAULT 'company_signup'
    CHECK (created_via IN ('company_signup', 'worker_contribution', 'backfill', 'admin_seed')),
  ADD COLUMN IF NOT EXISTS merged_into_id uuid REFERENCES public.companies(id);

COMMENT ON COLUMN public.companies.trust_tier IS
  'Catalog trust tier: unclaimed (worker-contributed, no powers), claimed '
  '(company-created or linked), verified (C4-1 claim flow, fenced).';
COMMENT ON COLUMN public.companies.created_via IS
  'How this catalog record originated. Existing rows are company_signup.';
COMMENT ON COLUMN public.companies.sending_domains IS
  'Exact-match domains for offer-ingest sender resolution. Read for trust '
  'only after C4-2a denylist ships — nothing in this slice consumes it '
  'for trust decisions.';
COMMENT ON COLUMN public.companies.normalized_name IS
  'Generated: lowercase, punctuation stripped, legal suffixes removed, '
  'whitespace collapsed. Match key for the catalog.';

-- ============================================================================
-- 3. Indexes — trigram for fuzzy candidate search, GIN for array lookups.
-- ============================================================================

CREATE INDEX IF NOT EXISTS companies_normalized_name_trgm
  ON public.companies USING gin (normalized_name extensions.gin_trgm_ops);

CREATE INDEX IF NOT EXISTS companies_aliases_gin
  ON public.companies USING gin (aliases);

CREATE INDEX IF NOT EXISTS companies_sending_domains_gin
  ON public.companies USING gin (sending_domains);
