import { serve } from "https://deno.land/std@0.192.0/http/server.ts";
import { createClient } from "npm:@supabase/supabase-js@2.39.0";
import { sendMail } from "../_shared/mail.ts";

/**
 * send-company-invite — CS-1 item 2 invite mailer.
 *
 * Contract:
 *  - POST only, caller's Supabase JWT required; the caller must be an
 *    owner/admin of the company that owns the invite (re-checked via the
 *    my_company_role RPC — the service client is only used to READ the
 *    invite row + token, never to authorize).
 *  - Body is { invite_id } ONLY — the recipient email, role, and token all
 *    come from the stored invite row. This function can never be used to
 *    mail an arbitrary address.
 *  - The invite token appears only inside the emailed link; it is never
 *    logged.
 *  - Already-accepted/revoked/expired invites are refused so a stale UI
 *    can't fire mail for a dead invite.
 */

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
const anonKey = Deno.env.get("SUPABASE_ANON_KEY") || "";
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
const APP_URL = Deno.env.get("APP_BASE_URL") || "https://flexzora.pro";

const ROLE_LABELS: Record<string, string> = {
  owner: "an owner",
  admin: "an admin",
  staff: "a staff member",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "method not allowed" }, 405);

  try {
    // --- Auth: caller JWT → user-scoped client for authorization ---------
    const jwt = req.headers.get("Authorization")?.replace("Bearer ", "") ?? "";
    if (!jwt) return json({ error: "unauthorized" }, 401);
    const userClient = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: `Bearer ${jwt}` } },
    });
    const { data: { user }, error: authError } = await userClient.auth.getUser();
    if (authError || !user) return json({ error: "unauthorized" }, 401);

    const body = await req.json().catch(() => ({}));
    const inviteId = typeof body?.invite_id === "string" ? body.invite_id : "";
    if (!/^[0-9a-f-]{36}$/i.test(inviteId)) return json({ error: "invalid invite_id" }, 400);

    // --- Load the invite (service role: company_invites is RPC-only) -----
    const admin = createClient(supabaseUrl, serviceKey);
    const { data: invite, error: inviteError } = await admin
      .from("company_invites")
      .select("id, company_id, email, member_role, token, expires_at, accepted_at, revoked_at")
      .eq("id", inviteId)
      .maybeSingle();
    if (inviteError) throw inviteError;
    if (!invite) return json({ error: "invite not found" }, 404);
    if (invite.accepted_at) return json({ error: "invite already accepted" }, 409);
    if (invite.revoked_at) return json({ error: "invite revoked" }, 409);
    if (new Date(invite.expires_at).getTime() <= Date.now()) {
      return json({ error: "invite expired" }, 409);
    }

    // --- Authorization: caller must manage THIS company ------------------
    const { data: role, error: roleError } = await userClient.rpc("my_company_role", {
      p_company_id: invite.company_id,
    });
    if (roleError) throw roleError;
    if (role !== "owner" && role !== "admin") {
      return json({ error: "forbidden" }, 403);
    }

    // --- Company name for the email copy ---------------------------------
    const { data: company } = await admin
      .from("companies")
      .select("name")
      .eq("id", invite.company_id)
      .maybeSingle();
    const companyName = company?.name ?? "a Flexzora company";
    const roleLabel = ROLE_LABELS[invite.member_role] ?? "a team member";
    const link = `${APP_URL}/invite/${invite.token}`;
    const expiryDate = new Date(invite.expires_at).toLocaleDateString("en-US", {
      month: "long", day: "numeric", year: "numeric",
    });

    const subject = `${companyName} invited you to their Flexzora team`;
    const html = `
      <div style="font-family:system-ui,sans-serif;max-width:560px;margin:0 auto">
        <p><strong>${companyName}</strong> invited you to join their team on Flexzora as ${roleLabel}.</p>
        <p><a href="${link}" style="display:inline-block;background:#2563eb;color:#ffffff;text-decoration:none;padding:12px 28px;border-radius:6px;font-size:15px;font-weight:600">Accept invitation</a></p>
        <p style="color:#666;font-size:13px">This invite was sent to ${invite.email} and expires ${expiryDate}. It works once — if it doesn't work, ask ${companyName} to send a fresh one.</p>
        <p style="color:#666;font-size:13px">If you weren't expecting this, you can ignore this email — nothing happens until the link is used.</p>
      </div>`;
    const text = `${companyName} invited you to join their Flexzora team as ${roleLabel}.\n\nAccept: ${link}\n\nSent to ${invite.email} — expires ${expiryDate}, single use.`;

    const result = await sendMail(
      { to: [invite.email], subject, html, text },
      {
        RESEND_API_KEY: Deno.env.get("RESEND_API_KEY"),
        RESEND_FROM_EMAIL: Deno.env.get("RESEND_FROM_EMAIL"),
        AGENTMAIL_API_KEY: Deno.env.get("AGENTMAIL_API_KEY"),
        AGENTMAIL_INBOX: Deno.env.get("AGENTMAIL_INBOX"),
      },
    );
    if (!result.sent) {
      console.error("send-company-invite: provider chain failed", result.provider);
      return json({ error: "email send failed" }, 502);
    }

    return json({ ok: true });
  } catch (e) {
    console.error("send-company-invite error:", e instanceof Error ? e.message : e);
    return json({ error: "internal error" }, 500);
  }
});
