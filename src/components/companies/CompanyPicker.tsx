import React, { useEffect, useRef, useState } from 'react';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import {
  Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle,
} from '@/components/ui/dialog';
import { Search, Plus, Building2, Loader2 } from 'lucide-react';
import { toast } from 'sonner';
import { supabase } from '@/lib/supabase';
import { CatalogCompanyResult } from '@/lib/types';
import { linkCompany, resolveCompany, searchCatalog } from '@/lib/workerCompanies';
import { useAuth } from '@/contexts/AuthContext';

// CompanyPicker — catalog thin slice C2-1. Typeahead over the company
// catalog (search_companies RPC: normalized-name + alias + domain, ranked
// by match quality; crew_count arrives only at the >=5 threshold or NULL).
//
// Selecting a result links it to the worker (worker_companies,
// source='signup'). "Add a company" runs resolve_company: created/name/
// domain tiers link immediately; candidate shows a confirm prompt and
// creates nothing on cancel.
//
// Privacy: the only other-worker datum that can appear is crew_count at
// >=5 — the server suppresses it below threshold, and nothing else about
// workers is rendered anywhere in this component.

export function TrustBadge({ tier }: { tier?: string | null }) {
  if (tier === 'verified') {
    return <Badge variant="default" className="text-[10px] px-1.5 py-0">Verified</Badge>;
  }
  if (tier === 'claimed') {
    return <Badge variant="secondary" className="text-[10px] px-1.5 py-0">Claimed</Badge>;
  }
  // unclaimed (or pre-catalog rows with no tier) — honest neutral label,
  // never implies verification that hasn't happened.
  return <Badge variant="outline" className="text-[10px] px-1.5 py-0">Unclaimed</Badge>;
}

interface Props {
  /** Company ids already linked — shown disabled. */
  linkedIds?: Set<string>;
  /** Called after any successful link so parents can refetch. */
  onChanged?: () => void;
}

const CompanyPicker: React.FC<Props> = ({ linkedIds, onChanged }) => {
  const { profile } = useAuth();
  const [query, setQuery] = useState('');
  const [results, setResults] = useState<CatalogCompanyResult[]>([]);
  const [searching, setSearching] = useState(false);
  const [unavailable, setUnavailable] = useState(false);
  const [open, setOpen] = useState(false);
  const [pendingCandidate, setPendingCandidate] = useState<CatalogCompanyResult | null>(null);
  const [busy, setBusy] = useState(false);
  const debounceRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  // Add-company inline form state.
  const [showAdd, setShowAdd] = useState(false);
  const [newName, setNewName] = useState('');
  const [newCity, setNewCity] = useState('');
  const [newWebsite, setNewWebsite] = useState('');

  useEffect(() => {
    if (debounceRef.current) clearTimeout(debounceRef.current);
    const q = query.trim();
    if (q.length < 2) {
      setResults([]);
      setOpen(false);
      return;
    }
    debounceRef.current = setTimeout(async () => {
      setSearching(true);
      const { data, error } = await searchCatalog(q);
      setSearching(false);
      if (error) {
        // Catalog RPCs missing (pre-migration deploy) or transient failure.
        setUnavailable(true);
        setResults([]);
        return;
      }
      setUnavailable(false);
      setResults(data);
      setOpen(true);
    }, 250);
    return () => { if (debounceRef.current) clearTimeout(debounceRef.current); };
  }, [query]);

  const doLink = async (companyId: string) => {
    if (!profile?.id) return;
    setBusy(true);
    const { error } = await linkCompany(profile.id, companyId, 'signup');
    setBusy(false);
    if (error) {
      if (/duplicate|unique/i.test(error)) {
        toast.info('Already in your companies');
      } else {
        toast.error(error);
      }
      return;
    }
    toast.success('Company added');
    setQuery('');
    setResults([]);
    setOpen(false);
    onChanged?.();
  };

  const handleSelect = async (c: CatalogCompanyResult) => {
    setOpen(false);
    setQuery('');
    setResults([]);
    await doLink(c.company_id);
  };

  const handleAddSubmit = async () => {
    const name = newName.trim();
    if (!name) {
      toast.error('Company name is required');
      return;
    }
    if (!profile?.id) return;
    setBusy(true);
    const { data, error } = await resolveCompany({
      name,
      domain: newWebsite.trim() || null,
      city: newCity.trim() || null,
    });
    setBusy(false);
    if (error || !data) {
      toast.error(error || 'Could not resolve company');
      return;
    }
    if (data.match_tier === 'candidate') {
      // Never auto-link a fuzzy match — confirm first; cancel creates
      // nothing. resolve_company returns only the id, so fetch the
      // candidate's display fields (companies SELECT is authenticated-read).
      const found = results.find((r) => r.company_id === data.company_id);
      let candidate = found ?? null;
      if (!candidate) {
        const { data: row } = await supabase
          .from('companies')
          .select('id, name, city, region, trust_tier')
          .eq('id', data.company_id)
          .maybeSingle();
        if (row) {
          candidate = {
            company_id: row.id,
            name: row.name,
            city: row.city ?? null,
            region: row.region ?? null,
            trust_tier: (row.trust_tier as CatalogCompanyResult['trust_tier']) ?? 'claimed',
            crew_count: null,
          };
        }
      }
      if (candidate) setPendingCandidate(candidate);
      else toast.error('Could not load the matching company');
      return;
    }
    // created | name | domain — link the resolved company.
    await doLink(data.company_id);
    setNewName(''); setNewCity(''); setNewWebsite(''); setShowAdd(false);
  };

  return (
    <div className="space-y-3">
      {/* Typeahead */}
      <div className="relative">
        <Search className="absolute left-3 top-1/2 -translate-y-1/2 h-4 w-4 text-muted-foreground" />
        <Input
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          onFocus={() => results.length && setOpen(true)}
          placeholder="Search companies crew work with…"
          className="pl-9"
          aria-label="Search companies"
        />
        {searching && (
          <Loader2 className="absolute right-3 top-1/2 -translate-y-1/2 h-4 w-4 animate-spin text-muted-foreground" />
        )}
        {open && results.length > 0 && (
          <div className="absolute z-20 mt-1 w-full rounded-md border bg-popover shadow-md max-h-72 overflow-auto">
            {results.map((c) => {
              const linked = linkedIds?.has(c.company_id);
              return (
                <button
                  key={c.company_id}
                  type="button"
                  disabled={linked || busy}
                  onClick={() => handleSelect(c)}
                  className="w-full flex items-center gap-3 px-3 py-2 text-left hover:bg-muted/60 disabled:opacity-50"
                >
                  <Building2 className="h-4 w-4 text-muted-foreground shrink-0" />
                  <div className="min-w-0 flex-1">
                    <div className="text-sm font-medium truncate">{c.name}</div>
                    <div className="text-xs text-muted-foreground truncate">
                      {[c.city, c.region].filter(Boolean).join(', ') || ' '}
                      {c.crew_count != null && ` · ${c.crew_count} crew`}
                    </div>
                  </div>
                  <TrustBadge tier={c.trust_tier} />
                </button>
              );
            })}
          </div>
        )}
        {open && !searching && query.trim().length >= 2 && results.length === 0 && !unavailable && (
          <div className="absolute z-20 mt-1 w-full rounded-md border bg-popover px-3 py-2 text-sm text-muted-foreground shadow-md">
            No catalog match — add it below.
          </div>
        )}
      </div>

      {unavailable && (
        <p className="text-xs text-muted-foreground">
          Company catalog isn't available yet — check back soon.
        </p>
      )}

      {/* Add-a-company inline form */}
      {!showAdd ? (
        <Button variant="outline" size="sm" onClick={() => setShowAdd(true)}>
          <Plus className="h-4 w-4 mr-1" /> Add a company
        </Button>
      ) : (
        <div className="rounded-md border p-3 space-y-2">
          <div>
            <Label htmlFor="new-co-name" className="text-xs">Company name *</Label>
            <Input
              id="new-co-name"
              value={newName}
              onChange={(e) => setNewName(e.target.value)}
              placeholder="e.g. Rhino Staging"
              className="h-9 mt-1"
            />
          </div>
          <div className="grid grid-cols-2 gap-2">
            <div>
              <Label htmlFor="new-co-city" className="text-xs">City</Label>
              <Input
                id="new-co-city"
                value={newCity}
                onChange={(e) => setNewCity(e.target.value)}
                className="h-9 mt-1"
              />
            </div>
            <div>
              <Label htmlFor="new-co-web" className="text-xs">Website</Label>
              <Input
                id="new-co-web"
                value={newWebsite}
                onChange={(e) => setNewWebsite(e.target.value)}
                placeholder="rhino.com"
                className="h-9 mt-1"
              />
            </div>
          </div>
          <div className="flex gap-2">
            <Button size="sm" onClick={handleAddSubmit} disabled={busy || !newName.trim()}>
              {busy ? <Loader2 className="h-4 w-4 animate-spin" /> : 'Add'}
            </Button>
            <Button size="sm" variant="ghost" onClick={() => setShowAdd(false)}>Cancel</Button>
          </div>
        </div>
      )}

      {/* Candidate confirm — fuzzy match, never auto-links */}
      <Dialog open={pendingCandidate !== null} onOpenChange={(o) => !o && setPendingCandidate(null)}>
        <DialogContent className="sm:max-w-[420px]">
          <DialogHeader>
            <DialogTitle>Did you mean this company?</DialogTitle>
            <DialogDescription>
              "{newName}" closely matches an existing catalog entry. Link to it,
              or cancel to add nothing.
            </DialogDescription>
          </DialogHeader>
          {pendingCandidate && (
            <div className="flex items-center gap-3 rounded-md border px-3 py-2">
              <Building2 className="h-4 w-4 text-muted-foreground" />
              <div className="flex-1 min-w-0">
                <div className="text-sm font-medium truncate">{pendingCandidate.name}</div>
                <div className="text-xs text-muted-foreground">
                  {[pendingCandidate.city, pendingCandidate.region].filter(Boolean).join(', ')}
                </div>
              </div>
              <TrustBadge tier={pendingCandidate.trust_tier} />
            </div>
          )}
          <DialogFooter>
            <Button variant="outline" onClick={() => setPendingCandidate(null)}>Cancel</Button>
            <Button
              disabled={busy}
              onClick={async () => {
                if (!pendingCandidate) return;
                const id = pendingCandidate.company_id;
                setPendingCandidate(null);
                await doLink(id);
                setNewName(''); setNewCity(''); setNewWebsite(''); setShowAdd(false);
              }}
            >
              Link to this company
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
};

export default CompanyPicker;
