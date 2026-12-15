import React, { useEffect, useRef, useState } from 'react';
import { useNavigate, useParams, Link } from 'react-router-dom';
import { toast } from 'sonner';
import { Button } from '@/components/ui/button';
import { Card, CardContent } from '@/components/ui/card';
import { Badge } from '@/components/ui/badge';
import { Skeleton } from '@/components/ui/skeleton';
import { PageShell } from '@/components/layout/PageShell';
import { useAuth } from '@/contexts/AuthContext';
import { invalidateCompanyMemberships } from '@/hooks/useMarketplace';
import { MembershipService } from '@/lib/membership/service';
import { CompanyInvitePreview } from '@/lib/types';
import { Building2, CheckCircle2, MailWarning, UserPlus } from 'lucide-react';

// /invite/:token — CS-1 item 2 landing page for company invites.
//
// States:
//   loading      — preview RPC in flight
//   missing      — unknown token (get_company_invite returns zero rows)
//   dead         — expired / used / revoked (plain-language message)
//   pending      — live invite. Unauthed → signup/signin CTAs that carry
//                  the token; authed → auto-accept once (joining with the
//                  invited role is the whole point of the link).
//
// The token rides through /auth as ?invite=<token>; AuthForm stores it in
// localStorage for the email-confirmation path and PendingInviteAcceptor
// redeems it wherever the user lands after confirming.

const ROLE_LABELS: Record<string, string> = {
  owner: 'an owner',
  admin: 'an admin',
  staff: 'a staff member',
};

const DEAD_COPY: Record<string, { title: string; body: string }> = {
  expired: {
    title: 'This invite has expired',
    body: 'Invites are valid for 14 days. Ask the company to send you a fresh one.',
  },
  used: {
    title: 'This invite was already used',
    body: 'Invite links work once. If this was you, you can sign in — you should already be a member. Otherwise ask the company for a new invite.',
  },
  revoked: {
    title: 'This invite was revoked',
    body: 'The company cancelled this invite. Ask them to send a new one if you still need access.',
  },
};

const InvitePage: React.FC = () => {
  const { token = '' } = useParams<{ token: string }>();
  const navigate = useNavigate();
  const { user, loading: authLoading } = useAuth();
  const [invite, setInvite] = useState<CompanyInvitePreview | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [loaded, setLoaded] = useState(false);
  const [accepting, setAccepting] = useState(false);
  const [accepted, setAccepted] = useState(false);
  const autoAcceptTried = useRef(false);

  useEffect(() => {
    let cancelled = false;
    MembershipService.getInvitePreview(token).then(({ data, error }) => {
      if (cancelled) return;
      if (error) setLoadError(error);
      else setInvite(data);
      setLoaded(true);
    });
    return () => { cancelled = true; };
  }, [token]);

  const accept = async () => {
    if (accepting || accepted) return;
    setAccepting(true);
    const { error } = await MembershipService.acceptInvite(token);
    setAccepting(false);
    if (error) {
      toast.error(error);
      // The invite may have died between preview and accept — refresh state.
      MembershipService.getInvitePreview(token).then(({ data }) => {
        if (data) setInvite(data);
      });
      return;
    }
    setAccepted(true);
    invalidateCompanyMemberships();
    toast.success("You're in — welcome to the team!");
    navigate('/dashboard', { replace: true });
  };

  // Authed + live invite → accept without a second click (spec: "no second
  // step"). The ref guards StrictMode double-effects.
  useEffect(() => {
    if (user && invite?.state === 'pending' && !accepted && !autoAcceptTried.current) {
      autoAcceptTried.current = true;
      accept();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user, invite?.state, accepted]);

  return (
    <PageShell width="narrow" className="mx-auto py-16">
      <Card>
        <CardContent className="p-8 space-y-5 text-center">
          {!loaded || authLoading ? (
            <div className="space-y-3">
              <Skeleton className="h-8 w-48 mx-auto" />
              <Skeleton className="h-4 w-64 mx-auto" />
              <Skeleton className="h-10 w-40 mx-auto" />
            </div>
          ) : loadError ? (
            <>
              <MailWarning className="w-10 h-10 mx-auto text-muted-foreground" />
              <h1 className="text-xl font-semibold">Something went wrong</h1>
              <p className="text-sm text-muted-foreground">{loadError}</p>
            </>
          ) : !invite ? (
            <>
              <MailWarning className="w-10 h-10 mx-auto text-muted-foreground" />
              <h1 className="text-xl font-semibold">Invite not found</h1>
              <p className="text-sm text-muted-foreground">
                This invite link isn't valid. Check that you copied the whole link from the email, or ask the company to resend it.
              </p>
            </>
          ) : invite.state !== 'pending' ? (
            <>
              <MailWarning className="w-10 h-10 mx-auto text-muted-foreground" />
              <h1 className="text-xl font-semibold">{DEAD_COPY[invite.state]?.title ?? 'Invite unavailable'}</h1>
              <p className="text-sm text-muted-foreground">{DEAD_COPY[invite.state]?.body}</p>
              <Button variant="outline" onClick={() => navigate('/auth')}>Go to sign in</Button>
            </>
          ) : accepted ? (
            <>
              <CheckCircle2 className="w-12 h-12 mx-auto text-success" />
              <h1 className="text-xl font-semibold">Welcome aboard</h1>
              <p className="text-sm text-muted-foreground">
                You've joined {invite.company_name} as {ROLE_LABELS[invite.member_role] ?? 'a team member'}. Taking you to your dashboard…
              </p>
            </>
          ) : user ? (
            <>
              <Building2 className="w-10 h-10 mx-auto text-primary" />
              <h1 className="text-xl font-semibold">{invite.company_name} invited you</h1>
              <p className="text-sm text-muted-foreground">
                Join as {ROLE_LABELS[invite.member_role] ?? 'a team member'} — sent to {invite.invited_email}.
              </p>
              <Button onClick={accept} disabled={accepting}>
                <UserPlus className="w-4 h-4 mr-2" />
                {accepting ? 'Joining…' : 'Accept invite'}
              </Button>
              {accepting && <p className="text-xs text-muted-foreground">Adding you to the team…</p>}
            </>
          ) : (
            <>
              <Building2 className="w-10 h-10 mx-auto text-primary" />
              <h1 className="text-xl font-semibold">{invite.company_name} invited you</h1>
              <p className="text-sm text-muted-foreground">
                Join their Flexzora team as {ROLE_LABELS[invite.member_role] ?? 'a team member'}.
                This invite was sent to <span className="font-medium text-foreground">{invite.invited_email}</span> —
                sign up or sign in with that email to accept.
              </p>
              <div className="flex flex-col gap-2 pt-1">
                <Button asChild>
                  <Link to={`/auth?mode=signup&invite=${encodeURIComponent(token)}`}>Create account</Link>
                </Button>
                <Button variant="outline" asChild>
                  <Link to={`/auth?invite=${encodeURIComponent(token)}`}>I already have an account</Link>
                </Button>
              </div>
              <Badge variant="outline" className="mx-auto">Expires {new Date(invite.expires_at).toLocaleDateString()}</Badge>
            </>
          )}
        </CardContent>
      </Card>
    </PageShell>
  );
};

export default InvitePage;
