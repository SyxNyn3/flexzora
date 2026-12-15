-- C1-2 (catalog thin slice, WO Dec 15): worker_companies — the worker's
-- private "my companies" list. Owner-only RLS for ALL operations; no
-- company-side read policy of any kind (privacy invariant 1).
--
-- my_rate_cents / my_contact_* / invoice_settings / notes are
-- worker-private by design: invariant 2 bans my_rate_cents from feeding
-- matching, scoring, ranking, or aggregates — its only consumers are the
-- owner's invoice prefill and ledger views (C3 invoicing is fenced).
--
-- Also closes the known seam: work_records.worker_company_id was a plain
-- uuid awaiting this table. Orphan check run before authoring: 0
-- non-null values in production, so the FK adds cleanly.

-- ============================================================================
-- 1. Table
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.worker_companies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  worker_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  relationship text NOT NULL DEFAULT 'works_for'
    CHECK (relationship IN ('works_for', 'worked_for', 'prospect')),
  -- Worker-private fields. Never company-visible, never aggregated.
  my_rate_cents bigint,
  my_contact_name text,
  my_contact_email text,
  -- Shape only (invoicing behavior is C3, fenced):
  --   {requires_invoice: bool, send_mode: 'manual'|'auto', terms_days: int}
  invoice_settings jsonb NOT NULL DEFAULT '{}'::jsonb,
  notes text,
  source text NOT NULL DEFAULT 'manual'
    CHECK (source IN ('signup', 'manual', 'backfill', 'offer')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (worker_id, company_id)
);

CREATE INDEX IF NOT EXISTS worker_companies_worker_idx
  ON public.worker_companies (worker_id);
CREATE INDEX IF NOT EXISTS worker_companies_company_idx
  ON public.worker_companies (company_id);

COMMENT ON TABLE public.worker_companies IS
  'Worker-private company links ("my companies"). Owner-only RLS; no '
  'company-side read path exists or may be added without a new WO.';
COMMENT ON COLUMN public.worker_companies.my_rate_cents IS
  'Worker-private rate. INVARIANT: never feeds matching, scoring, '
  'ranking, or aggregates — owner invoice prefill and ledger views only.';

-- ============================================================================
-- 2. RLS — owner-only for ALL operations. No company-side policy, ever.
-- ============================================================================

ALTER TABLE public.worker_companies ENABLE ROW LEVEL SECURITY;

CREATE POLICY "owner manages own company links" ON public.worker_companies
  FOR ALL TO authenticated
  USING (worker_id = public.current_profile_id())
  WITH CHECK (worker_id = public.current_profile_id());

-- Explicit privilege posture mirroring company_members: anon gets nothing,
-- authenticated relies on the owner-only policy above.
REVOKE ALL ON public.worker_companies FROM anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.worker_companies TO authenticated;

-- ============================================================================
-- 3. Close the seam: work_records.worker_company_id -> worker_companies(id)
--    ON DELETE SET NULL so removing a link never erases work history.
--    (Pre-checked: zero non-null values in production.)
-- ============================================================================

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'work_records_worker_company_id_fkey'
      AND conrelid = 'public.work_records'::regclass
  ) THEN
    ALTER TABLE public.work_records
      ADD CONSTRAINT work_records_worker_company_id_fkey
      FOREIGN KEY (worker_company_id)
      REFERENCES public.worker_companies(id)
      ON DELETE SET NULL;
  END IF;
END $$;
