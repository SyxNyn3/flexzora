import React, { useEffect, useRef } from 'react';
import { useLocation, useNavigate } from 'react-router-dom';
import { toast } from 'sonner';
import { useAuth } from '@/contexts/AuthContext';
import { invalidateCompanyMemberships } from '@/hooks/useMarketplace';
import { MembershipService } from '@/lib/membership/service';

// PendingInviteAcceptor — CS-1 item 2 safety net.
//
// Invite tokens reach an authed session two ways:
//   1. ?invite=<token> on the current URL (AuthForm redirects here after
//      sign-in/sign-up when the param survived), or
//   2. localStorage 'fz:pending-invite' — written by AuthForm when signup
//      requires email confirmation, so the token survives the inbox round
//      trip and redeems wherever the user lands after confirming.
//
// This component redeems whichever is present, exactly once, then clears
// both carriers. It renders nothing. /invite/:token pages handle their own
// accept, so this skips that path to avoid a double-redeem race.

const STORAGE_KEY = 'fz:pending-invite';

const PendingInviteAcceptor: React.FC = () => {
  const { user } = useAuth();
  const location = useLocation();
  const navigate = useNavigate();
  const tried = useRef<string | null>(null);

  useEffect(() => {
    if (!user) return;
    if (location.pathname.startsWith('/invite/')) return;

    const paramToken = new URLSearchParams(location.search).get('invite');
    const storedToken = localStorage.getItem(STORAGE_KEY);
    const token = paramToken ?? storedToken;
    if (!token || tried.current === token) return;
    tried.current = token;

    // Clear carriers up front so a failed accept doesn't loop toasts on
    // every navigation; the user can re-click the emailed link if needed.
    if (paramToken) {
      const params = new URLSearchParams(location.search);
      params.delete('invite');
      navigate({ pathname: location.pathname, search: params.toString() }, { replace: true });
    }
    localStorage.removeItem(STORAGE_KEY);

    MembershipService.acceptInvite(token).then(({ error }) => {
      if (error) {
        toast.error(`Invite not applied: ${error}`);
        return;
      }
      invalidateCompanyMemberships();
      toast.success("Invite accepted — you've joined the team!");
    });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user, location.pathname, location.search]);

  return null;
};

export default PendingInviteAcceptor;
