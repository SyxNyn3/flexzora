import React, { useCallback, useEffect, useState } from 'react';
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Skeleton } from '@/components/ui/skeleton';
import { Building2, X } from 'lucide-react';
import { toast } from 'sonner';
import { useAuth } from '@/contexts/AuthContext';
import { WorkerCompanyLink } from '@/lib/types';
import { listMyCompanies, unlinkCompany } from '@/lib/workerCompanies';
import CompanyPicker, { TrustBadge } from '@/components/companies/CompanyPicker';

// MyCompaniesCard — the worker's private "companies I work with" list
// (C2-1 profile surface). Owner-only data; the picker handles search,
// resolve-or-create, and candidate confirm. Used on /my-companies and
// embedded in ProfilePage.

const RELATIONSHIP_LABELS: Record<string, string> = {
  works_for: 'Works for',
  worked_for: 'Worked for',
  prospect: 'Prospect',
};

const MyCompaniesCard: React.FC = () => {
  const { profile } = useAuth();
  const [links, setLinks] = useState<WorkerCompanyLink[] | null>(null);
  const [unavailable, setUnavailable] = useState(false);
  const [removing, setRemoving] = useState<string | null>(null);

  const refresh = useCallback(async () => {
    if (!profile?.id) return;
    const { data, error } = await listMyCompanies(profile.id);
    if (error) {
      // Pre-migration deploy: table doesn't exist yet — degrade quietly.
      setUnavailable(true);
      setLinks([]);
      return;
    }
    setUnavailable(false);
    setLinks(data);
  }, [profile?.id]);

  useEffect(() => { refresh(); }, [refresh]);

  const handleRemove = async (link: WorkerCompanyLink) => {
    setRemoving(link.id);
    const { error } = await unlinkCompany(link.id);
    setRemoving(null);
    if (error) {
      toast.error(error);
      return;
    }
    toast.success('Removed');
    refresh();
  };

  const linkedIds = new Set((links ?? []).map((l) => l.company_id));

  return (
    <Card>
      <CardHeader>
        <CardTitle>My companies</CardTitle>
        <CardDescription>
          The companies you work with — your rates, contacts, and invoice
          settings stay private to you.
        </CardDescription>
      </CardHeader>
      <CardContent className="space-y-4">
        {unavailable ? (
          <p className="text-sm text-muted-foreground">
            The companies catalog isn't available yet — check back soon.
          </p>
        ) : links === null ? (
          <div className="space-y-2">
            <Skeleton className="h-12 w-full" />
            <Skeleton className="h-12 w-full" />
          </div>
        ) : (
          <>
            {links.length > 0 && (
              <div className="space-y-2">
                {links.map((l) => (
                  <div
                    key={l.id}
                    className="flex items-center gap-3 rounded-md border px-3 py-2"
                  >
                    <Building2 className="h-4 w-4 text-muted-foreground shrink-0" />
                    <div className="min-w-0 flex-1">
                      <div className="text-sm font-medium truncate">
                        {l.company?.name ?? 'Unknown company'}
                      </div>
                      <div className="text-xs text-muted-foreground truncate">
                        {[l.company?.city, l.company?.region].filter(Boolean).join(', ')}
                        {' · '}{RELATIONSHIP_LABELS[l.relationship] ?? l.relationship}
                      </div>
                    </div>
                    <TrustBadge tier={l.company?.trust_tier} />
                    <Button
                      size="sm"
                      variant="ghost"
                      className="h-8 w-8 p-0 text-muted-foreground hover:text-destructive"
                      disabled={removing === l.id}
                      onClick={() => handleRemove(l)}
                      aria-label={`Remove ${l.company?.name ?? 'company'}`}
                    >
                      <X className="h-4 w-4" />
                    </Button>
                  </div>
                ))}
              </div>
            )}
            <CompanyPicker linkedIds={linkedIds} onChanged={refresh} />
          </>
        )}
      </CardContent>
    </Card>
  );
};

export default MyCompaniesCard;
