/**
 * Everly account deletion.
 *
 * Deletes the calling user's auth account (cascades to profiles, credits,
 * subscriptions and usage rows via on delete cascade). The client offers the
 * user a choice about local data separately — this endpoint only touches the
 * cloud account.
 *
 * Requires a recent re-authentication token: pass the current session's
 * access token; the user must confirm in the client UI before calling.
 */

import { authenticatedUser, corsHeaders, json, env } from "../_shared/shared.ts";

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: corsHeaders });
  if (request.method !== "POST") return json(405, { message: "method_not_allowed" });

  const user = await authenticatedUser(request);
  if (!user) return json(401, { message: "authentication_required" });

  let confirmEmail = "";
  try {
    const body = await request.json();
    confirmEmail = typeof body?.confirm_email === "string" ? body.confirm_email.trim().toLowerCase() : "";
  } catch { /* empty body → confirmation below fails */ }

  // Require the user's own email as confirmation, so an accidental call (or a
  // stolen brief token) cannot delete the account without knowing the login.
  if (!confirmEmail || !user.email || confirmEmail !== user.email.toLowerCase()) {
    return json(400, { message: "email_confirmation_mismatch" });
  }

  const supabaseURL = env("SUPABASE_URL");
  const serviceKey = env("SUPABASE_SERVICE_ROLE_KEY");

  // Delete the auth user; ON DELETE CASCADE removes every dependent row.
  const response = await fetch(`${supabaseURL}/auth/v1/admin/users/${user.id}`, {
    method: "DELETE",
    headers: {
      apikey: serviceKey,
      authorization: `Bearer ${serviceKey}`,
      "content-type": "application/json",
    },
  });

  if (!response.ok && response.status !== 404) {
    const details = await response.text().catch(() => "");
    console.error("everly_delete_account_failed", { status: response.status, details: details.slice(0, 500) });
    return json(500, { message: "account_deletion_failed" });
  }

  return json(200, { deleted: true });
});
