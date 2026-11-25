/**
 * Everly subscription simulator (simulated store checkout).
 *
 * Simulates the payment layer for subscriptions and credit packs. The catalog,
 * final price and granted credits always come from `admin_settle_checkout` on
 * the server side — the client only sends the product code and billing
 * interval. When real payments are integrated later, only this function (and
 * the client's payment sheet) changes; the DB layer stays.
 *
 * Set ALLOW_SUBSCRIPTION_SIMULATION=true to enable. Keep it true while the app
 * uses simulated payments; turn it off before shipping real payments.
 */

import { authenticatedUser, corsHeaders, json, serviceRPC } from "../_shared/shared.ts";

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: corsHeaders });
  if (request.method !== "POST") return json(405, { message: "method_not_allowed" });

  if (Deno.env.get("ALLOW_SUBSCRIPTION_SIMULATION") !== "true") {
    return json(403, { message: "subscription_simulation_disabled" });
  }

  const user = await authenticatedUser(request);
  if (!user) return json(401, { message: "authentication_required" });

  let body: Record<string, unknown>;
  try { body = await request.json(); } catch { return json(400, { message: "invalid_json" }); }

  const action = typeof body.action === "string" ? body.action : "";
  const eventKey = typeof body.event_key === "string" && body.event_key.trim()
    ? body.event_key.trim()
    : crypto.randomUUID();

  try {
    if (action === "checkout") {
      const productCode = typeof body.product_code === "string" ? body.product_code.trim().toLowerCase() : "";
      const billingInterval = typeof body.billing_interval === "string" ? body.billing_interval.trim().toLowerCase() : "";
      if (!productCode) return json(400, { message: "invalid_checkout_product" });

      // Catalog validation is server-side in admin_settle_checkout.
      const result = await serviceRPC("admin_settle_checkout", {
        p_user_id: user.id,
        p_product_code: productCode,
        p_billing_interval: billingInterval || null,
        p_event_key: eventKey,
      });
      return json(200, result);
    }

    if (action === "peach_coin_checkout") {
      if (typeof body.event_key !== "string" || !body.event_key.trim()) {
        return json(400, { message: "invalid_event_key" });
      }
      const productCode = typeof body.product_code === "string" ? body.product_code.trim().toLowerCase() : "";
      if (!productCode) return json(400, { message: "invalid_checkout_product" });
      const result = await serviceRPC("admin_settle_peach_coin_checkout", {
        p_user_id: user.id,
        p_product_code: productCode,
        p_event_key: eventKey,
      });
      return json(200, result);
    }

    const allowedActions = new Set([
      "activate",
      "upgrade",
      "schedule_downgrade",
      "renew",
      "cancel_at_period_end",
      "expire",
    ]);
    if (!allowedActions.has(action)) return json(400, { message: "invalid_simulation_action" });

    const result = await serviceRPC("admin_simulate_subscription", {
      p_user_id: user.id,
      p_action: action,
      p_plan_code: typeof body.plan_code === "string" ? body.plan_code : null,
      p_period_days: typeof body.period_days === "number" ? Math.trunc(body.period_days) : 30,
      p_event_key: eventKey,
    });
    return json(200, result);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    console.error("everly_subscription_simulator", { action, message });
    return json(500, { message: message.slice(0, 200) });
  }
});
