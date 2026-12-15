import { supabase } from '@/lib/supabase';
import {
  CatalogCompanyResult,
  ResolveCompanyResult,
  WorkerCompany,
  WorkerCompanyLink,
} from '@/lib/types';

// Catalog thin slice (C1-2/C1-3/D1) — worker-side "my companies" data
// access. Everything here is owner-scoped: worker_companies RLS is
// owner-only, and the catalog RPCs return safe fields only (crew_count is
// threshold-gated server-side at >=5).
//
// Pre-migration safety: until the catalog migrations are applied, these
// calls return PostgREST errors which the UI surfaces as an "unavailable"
// state rather than crashing.

export async function searchCatalog(query: string) {
  const { data, error } = await supabase.rpc('search_companies', {
    p_query: query,
    p_limit: 8,
  });
  return { data: (data ?? []) as CatalogCompanyResult[], error: error?.message ?? null };
}

export async function resolveCompany(input: {
  name: string;
  domain?: string | null;
  city?: string | null;
  region?: string | null;
}) {
  const { data, error } = await supabase.rpc('resolve_company', {
    p_name: input.name,
    p_domain: input.domain ?? null,
    p_city: input.city ?? null,
    p_region: input.region ?? null,
    p_created_via: 'worker_contribution',
  });
  const row = (data ?? [])[0] as ResolveCompanyResult | undefined;
  return { data: row ?? null, error: error?.message ?? null };
}

/** The worker's own company links, joined to catalog display fields. */
export async function listMyCompanies(workerId: string) {
  const { data, error } = await supabase
    .from('worker_companies')
    .select('*, company:companies(id, name, city, region, trust_tier)')
    .eq('worker_id', workerId)
    .order('created_at', { ascending: false });
  return { data: (data ?? []) as WorkerCompanyLink[], error: error?.message ?? null };
}

export async function linkCompany(workerId: string, companyId: string, source: WorkerCompany['source'] = 'signup') {
  const { data, error } = await supabase
    .from('worker_companies')
    .insert({ worker_id: workerId, company_id: companyId, source })
    .select()
    .single();
  return { data: (data ?? null) as WorkerCompany | null, error: error?.message ?? null };
}

export async function unlinkCompany(linkId: string) {
  const { error } = await supabase
    .from('worker_companies')
    .delete()
    .eq('id', linkId);
  return { error: error?.message ?? null };
}
