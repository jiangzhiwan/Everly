import { corsHeaders, env, json, serviceRPC } from "../_shared/shared.ts";

function invalidCredentials() {
  return json(400, { error_code: "invalid_credentials" });
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response(null, { headers: corsHeaders });
  if (request.method !== "POST") return json(405, { error_code: "method_not_allowed" });

  try {
    const body = await request.json().catch(() => null);
    const uid = body?.uid;
    const password = body?.password;
    if (typeof uid !== "string" || !/^[1-9][0-9]{6}$/.test(uid) ||
      typeof password !== "string" || password.length === 0 || password.length > 4096) {
      return invalidCredentials();
    }

    const email = await serviceRPC<string | null>("resolve_uid_login_email", { p_uid: Number(uid) });
    // Route misses through the password endpoint too, so they share Auth's
    // rate limit and never get a different credentials error.
    const response = await fetch(`${env("SUPABASE_URL")}/auth/v1/token?grant_type=password`, {
      method: "POST",
      headers: { apikey: env("SUPABASE_ANON_KEY"), "content-type": "application/json" },
      body: JSON.stringify({ email: email ?? `${crypto.randomUUID()}@uid.invalid`, password }),
    });
    if (response.status === 429) return json(429, { error_code: "over_request_rate_limit" });
    if (response.status >= 500) return json(503, { error_code: "service_unavailable" });
    if (!email || !response.ok) return invalidCredentials();

    // The signed-in user receives the normal GoTrue session. Failed logins
    // never return an email address or the upstream response.
    return new Response(response.body, {
      headers: {
        ...corsHeaders,
        "content-type": "application/json; charset=utf-8",
        "cache-control": "no-store",
      },
    });
  } catch {
    return json(503, { error_code: "service_unavailable" });
  }
});
