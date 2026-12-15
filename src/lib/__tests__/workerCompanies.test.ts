import { describe, expect, it, vi, beforeEach } from 'vitest';

// Contract tests for the C1-2/C1-3/D1 service layer — verifies the exact
// RPC names, parameter names, and row shapes the migrations define, and
// that worker_companies writes always carry an explicit source.

const rpc = vi.fn();
const from = vi.fn();

vi.mock('@/lib/supabase', () => ({
  supabase: {
    rpc: (...args: unknown[]) => rpc(...args),
    from: (...args: unknown[]) => from(...args),
  },
}));

import { linkCompany, listMyCompanies, resolveCompany, searchCatalog, unlinkCompany } from '../workerCompanies';

beforeEach(() => {
  rpc.mockReset();
  from.mockReset();
});

describe('searchCatalog', () => {
  it('calls search_companies with the picker contract (limit 8)', async () => {
    rpc.mockResolvedValue({ data: [{ company_id: 'c1', name: 'Rhino', city: null, region: null, trust_tier: 'claimed', crew_count: null }], error: null });
    const { data, error } = await searchCatalog('rhino');
    expect(error).toBeNull();
    expect(rpc).toHaveBeenCalledWith('search_companies', { p_query: 'rhino', p_limit: 8 });
    expect(data[0].crew_count).toBeNull();
  });

  it('surfaces RPC errors instead of throwing (pre-migration degrade)', async () => {
    rpc.mockResolvedValue({ data: null, error: { message: 'function not found' } });
    const { data, error } = await searchCatalog('x');
    expect(data).toEqual([]);
    expect(error).toBe('function not found');
  });
});

describe('resolveCompany', () => {
  it('passes worker_contribution as created_via and returns the first row', async () => {
    rpc.mockResolvedValue({ data: [{ company_id: 'c9', match_tier: 'candidate' }], error: null });
    const { data } = await resolveCompany({ name: 'Rhino Stageing', city: 'Ashville' });
    expect(rpc).toHaveBeenCalledWith('resolve_company', {
      p_name: 'Rhino Stageing',
      p_domain: null,
      p_city: 'Ashville',
      p_region: null,
      p_created_via: 'worker_contribution',
    });
    expect(data?.match_tier).toBe('candidate');
  });
});

describe('worker_companies writes', () => {
  it('linkCompany inserts with explicit source and returns the row', async () => {
    const single = vi.fn().mockResolvedValue({ data: { id: 'l1' }, error: null });
    const select = vi.fn().mockReturnValue({ single });
    const insert = vi.fn().mockReturnValue({ select });
    from.mockReturnValue({ insert });
    const { data, error } = await linkCompany('w1', 'c1');
    expect(error).toBeNull();
    expect(from).toHaveBeenCalledWith('worker_companies');
    expect(insert).toHaveBeenCalledWith({ worker_id: 'w1', company_id: 'c1', source: 'signup' });
    expect(data?.id).toBe('l1');
  });

  it('unlinkCompany deletes by link id only', async () => {
    const eq = vi.fn().mockResolvedValue({ error: null });
    const del = vi.fn().mockReturnValue({ eq });
    from.mockReturnValue({ delete: del });
    const { error } = await unlinkCompany('l1');
    expect(error).toBeNull();
    expect(del).toHaveBeenCalled();
    expect(eq).toHaveBeenCalledWith('id', 'l1');
  });
});

describe('listMyCompanies', () => {
  it('scopes the select to the worker and joins catalog display fields', async () => {
    const order = vi.fn().mockResolvedValue({ data: [], error: null });
    const eq = vi.fn().mockReturnValue({ order });
    const select = vi.fn().mockReturnValue({ eq });
    from.mockReturnValue({ select });
    await listMyCompanies('w1');
    expect(select).toHaveBeenCalledWith('*, company:companies(id, name, city, region, trust_tier)');
    expect(eq).toHaveBeenCalledWith('worker_id', 'w1');
  });
});
