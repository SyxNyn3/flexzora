// MembershipService — company member administration (company_members).
//
// All writes go through SECURITY DEFINER RPCs; company_members itself is
// SELECT-only for API roles. The RPCs enforce owner/admin authorization,
// the last-owner guard, and the 50-member cap server-side, so this service
// is a thin typed wrapper that surfaces Postgres error messages verbatim —
// the UI toasts them directly.
import { supabase } from '@/lib/supabase';
import { CompanyInvite, CompanyInvitePreview, CompanyMemberEntry, CompanyMemberRole } from '@/lib/types';

type Result<T> = { data: T; error: string | null };
const ok = <T>(data: T): Result<T> => ({ data, error: null });
const fail = <T>(fallback: T, error: unknown): Result<T> => ({
  data: fallback,
  error: error instanceof Error ? error.message : String(error),
});

export class MembershipService {
  /** Roster for a company. Any member (incl. staff) may call this. */
  static async listMembers(companyId: string): Promise<Result<CompanyMemberEntry[]>> {
    try {
      const { data, error } = await supabase.rpc('company_members_list', { p_company_id: companyId });
      if (error) throw error;
      return ok((data ?? []) as CompanyMemberEntry[]);
    } catch (e) {
      return fail([], e);
    }
  }

  /** Add an existing Flexzora account by email. Owner/admin only (enforced in the RPC). */
  static async addMember(
    companyId: string,
    email: string,
    memberRole: CompanyMemberRole = 'staff',
  ): Promise<Result<string | null>> {
    try {
      const { data, error } = await supabase.rpc('add_company_member', {
        p_company_id: companyId,
        p_email: email,
        p_member_role: memberRole,
      });
      if (error) throw error;
      return ok((data as string | null) ?? null);
    } catch (e) {
      return fail(null, e);
    }
  }

  /** Change a member's role. Owner/admin only; last-owner guard applies. */
  static async updateMemberRole(
    companyId: string,
    profileId: string,
    memberRole: CompanyMemberRole,
  ): Promise<Result<boolean>> {
    try {
      const { error } = await supabase.rpc('update_company_member_role', {
        p_company_id: companyId,
        p_profile_id: profileId,
        p_member_role: memberRole,
      });
      if (error) throw error;
      return ok(true);
    } catch (e) {
      return fail(false, e);
    }
  }

  /**
   * Remove a member. Owner/admin may remove others; anyone may remove
   * themselves (leave company). Last-owner guard applies to every path.
   */
  static async removeMember(companyId: string, profileId: string): Promise<Result<boolean>> {
    try {
      const { error } = await supabase.rpc('remove_company_member', {
        p_company_id: companyId,
        p_profile_id: profileId,
      });
      if (error) throw error;
      return ok(true);
    } catch (e) {
      return fail(false, e);
    }
  }

  // --- Invites (CS-1 item 2) -------------------------------------------------
  // Token invites for people WITHOUT an account. All rules (expiry,
  // single-use, revocation, role-escalation, email binding) are enforced in
  // the RPCs; these are thin typed wrappers.

  /** Mint an invite; returns the invite id used by send-company-invite. */
  static async createInvite(
    companyId: string,
    email: string,
    memberRole: CompanyMemberRole = 'staff',
  ): Promise<Result<string | null>> {
    try {
      const { data, error } = await supabase.rpc('create_company_invite', {
        p_company_id: companyId,
        p_email: email,
        p_member_role: memberRole,
      });
      if (error) throw error;
      return ok((data as string | null) ?? null);
    } catch (e) {
      return fail(null, e);
    }
  }

  /** Invite roster for owner/admin. Tokens are never returned by the RPC. */
  static async listInvites(companyId: string): Promise<Result<CompanyInvite[]>> {
    try {
      const { data, error } = await supabase.rpc('list_company_invites', {
        p_company_id: companyId,
      });
      if (error) throw error;
      return ok((data ?? []) as CompanyInvite[]);
    } catch (e) {
      return fail([], e);
    }
  }

  static async revokeInvite(inviteId: string): Promise<Result<boolean>> {
    try {
      const { error } = await supabase.rpc('revoke_company_invite', {
        p_invite_id: inviteId,
      });
      if (error) throw error;
      return ok(true);
    } catch (e) {
      return fail(false, e);
    }
  }

  /**
   * Fire the invite email via the send-company-invite edge function. The
   * function re-authorizes the caller and reads recipient/role/token from
   * the stored invite — nothing about the email is caller-controlled.
   */
  static async sendInviteEmail(inviteId: string): Promise<Result<boolean>> {
    try {
      const { error } = await supabase.functions.invoke('send-company-invite', {
        body: { invite_id: inviteId },
      });
      if (error) throw error;
      return ok(true);
    } catch (e) {
      return fail(false, e);
    }
  }

  /** Public preview for the /invite/:token landing page (anon-granted RPC). */
  static async getInvitePreview(token: string): Promise<Result<CompanyInvitePreview | null>> {
    try {
      const { data, error } = await supabase.rpc('get_company_invite', {
        p_token: token,
      });
      if (error) throw error;
      const row = Array.isArray(data) ? data[0] : data;
      return ok((row ?? null) as CompanyInvitePreview | null);
    } catch (e) {
      return fail(null, e);
    }
  }

  /** Redeem an invite post-auth; returns the company_id joined. */
  static async acceptInvite(token: string): Promise<Result<string | null>> {
    try {
      const { data, error } = await supabase.rpc('accept_company_invite', {
        p_token: token,
      });
      if (error) throw error;
      return ok((data as string | null) ?? null);
    } catch (e) {
      return fail(null, e);
    }
  }
}
