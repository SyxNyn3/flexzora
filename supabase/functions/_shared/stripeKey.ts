// Stripe secret-key resolution shared by every Stripe-touching edge
// function. The deployed Supabase secret was set under the plural name
// STRIPE_SECRET_KEYS, but all functions historically read the singular
// STRIPE_SECRET_KEY — the mismatch made every Stripe function crash at
// module boot (WORKER_ERROR) and silently killed the whole payments
// surface. Accept both names; a correctly-named singular secret always
// wins so a future rotation can use the canonical name.
export function stripeSecretKey(): string {
  return Deno.env.get("STRIPE_SECRET_KEY") ?? Deno.env.get("STRIPE_SECRET_KEYS") ?? "";
}
