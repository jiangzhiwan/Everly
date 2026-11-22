/**
 * Shared primitives for the Everly edge functions.
 *
 * Mirrors the 月知遥 `_shared` module, reduced to what the Everly gateway
 * needs: CORS, JSON responses, JWT verification and service-role RPC calls.
 */

export const corsHeaders = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "authorization, apikey, content-type, x-everly-request-id",
  "access-control-allow-methods": "POST, OPTIONS",
};

export function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "content-type": "application/json; charset=utf-8" },
  });
}

export function env(name: string): string {
  const value = Deno.env.get(name);
  if (!value) throw new Error(`missing_edge_secret:${name}`);
  return value;
}

export async function authenticatedUser(
  request: Request,
): Promise<{ id: string; email: string | null } | null> {
  const authorization = request.headers.get("authorization") ?? "";
  if (!authorization.toLowerCase().startsWith("bearer ")) return null;
  const supabaseURL = env("SUPABASE_URL");
  const projectKey = Deno.env.get("SUPABASE_ANON_KEY") ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const response = await fetch(`${supabaseURL}/auth/v1/user`, {
    headers: { apikey: projectKey, authorization },
  });
  if (!response.ok) return null;
  const user = await response.json().catch(() => null);
  return typeof user?.id === "string"
    ? { id: user.id, email: typeof user?.email === "string" ? user.email : null }
    : null;
}

export async function serviceRPC<T>(name: string, body: Record<string, unknown>): Promise<T> {
  const supabaseURL = env("SUPABASE_URL");
  const serviceKey = env("SUPABASE_SERVICE_ROLE_KEY");
  const response = await fetch(`${supabaseURL}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: {
      apikey: serviceKey,
      authorization: `Bearer ${serviceKey}`,
      "content-type": "application/json",
    },
    body: JSON.stringify(body),
  });
  const text = await response.text();
  if (!response.ok) {
    let message = text;
    try { message = JSON.parse(text)?.message ?? text; } catch { /* keep text */ }
    throw new Error(message.slice(0, 500));
  }
  return (text ? JSON.parse(text) : null) as T;
}

/** Chat completions endpoint from an OpenAI-compatible base URL. */
export function chatEndpoint(baseURL: string): string {
  const trimmed = baseURL.replace(/\/+$/, "");
  return /\/v\d+(?:beta)?$/i.test(trimmed) ? `${trimmed}/chat/completions` : `${trimmed}/v1/chat/completions`;
}

/** Image generations endpoint from an OpenAI-compatible base URL. */
export function imageEndpoint(baseURL: string): string {
  const trimmed = baseURL.replace(/\/+$/, "");
  return /\/v\d+(?:beta)?$/i.test(trimmed) ? `${trimmed}/images/generations` : `${trimmed}/v1/images/generations`;
}

export function integer(value: unknown): number {
  return typeof value === "number" && Number.isFinite(value) ? Math.max(0, Math.trunc(value)) : 0;
}
