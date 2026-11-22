/**
 * Everly AI gateway (OpenAI-compatible only).
 *
 * Routes:
 *   POST /ai-gateway            → chat completions (capability: chat or vision)
 *   POST /ai-gateway?cap=image  → image generations (capability: image)
 *
 * Per-call billing: `cloud_begin_ai_request` reserves credits, the upstream is
 * called with the server-side key, and `cloud_settle_ai_request` charges on
 * success (release on failure). Idempotency comes from x-everly-request-id.
 *
 * Secrets (configure in the Supabase dashboard):
 *   OPENAI_COMPATIBLE_BASE_URL  upstream base URL, e.g. https://api.xx.com
 *   OPENAI_COMPATIBLE_KEY       upstream API key (never leaves the server)
 *   OPENAI_COMPATIBLE_MODEL     default chat model name (optional override)
 *   OPENAI_COMPATIBLE_IMAGE_MODEL  image model name (optional override)
 */

import { authenticatedUser, chatEndpoint, corsHeaders, env, imageEndpoint, json, serviceRPC } from "../_shared/shared.ts";

type BeginResult = {
  request_id: string;
  capability: string;
  reserved_credits: number;
};

function publicError(error: unknown): { status: number; code: string; message: string } {
  const value = error instanceof Error ? error.message : String(error);
  const mappings: Array<[string, number, string, string]> = [
    ["insufficient_credits", 402, "insufficient_credits", "积分余额不足，请先获取积分。"],
    ["duplicate_request_key", 409, "duplicate_request", "重复的请求标识，请稍后重试。"],
    ["invalid_capability", 400, "invalid_capability", "不支持的 AI 能力类型。"],
    ["capability_not_priced", 500, "capability_not_priced", "该能力尚未配置计费，请联系管理员。"],
    ["authentication_required", 401, "authentication_required", "请先登录 Everly 账号。"],
  ];
  const match = mappings.find(([needle]) => value.includes(needle));
  if (match) return { status: match[1], code: match[2], message: match[3] };
  return { status: 500, code: "gateway_error", message: "云端网关暂时不可用，请稍后再试。" };
}

async function settle(requestID: string, succeeded: boolean, providerRequestID?: string | null, errorCode?: string | null): Promise<void> {
  await serviceRPC("cloud_settle_ai_request", {
    p_request_id: requestID,
    p_succeeded: succeeded,
    p_provider_request_id: providerRequestID ?? null,
    p_error_code: errorCode ?? null,
  }).catch(() => undefined);
}

async function release(requestID: string, errorCode: string): Promise<void> {
  await serviceRPC("cloud_release_ai_request", {
    p_request_id: requestID,
    p_error_code: errorCode,
  }).catch(() => undefined);
}

/** Parses usage tokens from an OpenAI-compatible SSE payload line. */
function consumeSSEText(text: string, usage: { input: number; output: number }, buffer: { text: string }): void {
  buffer.text += text;
  const lines = buffer.text.split("\n");
  buffer.text = lines.pop() ?? "";
  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed.startsWith("data:")) continue;
    const payload = trimmed.slice(5).trim();
    if (!payload || payload === "[DONE]") continue;
    try {
      const parsed = JSON.parse(payload);
      const raw = parsed?.usage;
      if (!raw) continue;
      if (typeof raw.prompt_tokens === "number") usage.input = raw.prompt_tokens;
      if (typeof raw.completion_tokens === "number") usage.output = raw.completion_tokens;
    } catch { /* partial or keepalive line */ }
  }
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: corsHeaders });
  if (request.method !== "POST") return json(405, { error: { code: "method_not_allowed", message: "只允许 POST 请求。" } });

  const contentLength = Number(request.headers.get("content-length") ?? 0);
  if (contentLength > 12 * 1024 * 1024) {
    return json(413, { error: { code: "request_too_large", message: "请求超过大小限制。" } });
  }

  const user = await authenticatedUser(request);
  if (!user) return json(401, { error: { code: "authentication_required", message: "请先登录 Everly 账号。" } });

  let body: Record<string, any>;
  try {
    const text = await request.text();
    if (text.length > 12 * 1024 * 1024) {
      return json(413, { error: { code: "request_too_large", message: "请求超过大小限制。" } });
    }
    body = JSON.parse(text);
  } catch {
    return json(400, { error: { code: "invalid_json", message: "请求格式无效。" } });
  }

  // Capability: image generations are a separate route; chat covers text and
  // vision (a request containing image parts is billed as vision by the client
  // declaring ?cap=vision).
  const capabilityParam = new URL(request.url).searchParams.get("cap") ?? "chat";
  const capability = capabilityParam === "image" ? "image" : capabilityParam === "vision" ? "vision" : "chat";

  const rawRequestID = request.headers.get("x-everly-request-id") ?? crypto.randomUUID();
  const requestKey = /^[A-Za-z0-9:_-]{8,180}$/.test(rawRequestID) ? rawRequestID : crypto.randomUUID();

  // Reserve credits.
  let begin: BeginResult;
  try {
    begin = await serviceRPC<BeginResult>("cloud_begin_ai_request", {
      p_user_id: user.id,
      p_capability: capability,
      p_request_key: requestKey,
    });
  } catch (error) {
    const mapped = publicError(error);
    return json(mapped.status, { error: { code: mapped.code, message: mapped.message } });
  }

  // Build the upstream request.
  const baseURL = env("OPENAI_COMPATIBLE_BASE_URL");
  const upstreamKey = env("OPENAI_COMPATIBLE_KEY");

  let upstreamURL: string;
  let upstreamBody: Record<string, unknown>;
  const headers: Record<string, string> = {
    "content-type": "application/json",
    authorization: `Bearer ${upstreamKey}`,
  };

  if (capability === "image") {
    const imageModel = Deno.env.get("OPENAI_COMPATIBLE_IMAGE_MODEL");
    upstreamURL = imageEndpoint(baseURL);
    upstreamBody = {
      model: typeof body.model === "string" && body.model.trim() ? body.model.trim() : imageModel,
      prompt: typeof body.prompt === "string" ? body.prompt : "",
      n: 1,
      size: typeof body.size === "string" ? body.size : "1024x1024",
      response_format: "b64_json",
    };
    if (!upstreamBody.model) {
      await release(begin.request_id, "image_model_not_configured");
      return json(503, { error: { code: "image_model_not_configured", message: "图片模型尚未配置。" } });
    }
    if (!upstreamBody.prompt) {
      await release(begin.request_id, "prompt_required");
      return json(400, { error: { code: "prompt_required", message: "缺少生成提示词。" } });
    }
  } else {
    const defaultModel = Deno.env.get("OPENAI_COMPATIBLE_MODEL");
    const model = typeof body.model === "string" && body.model.trim() ? body.model.trim() : defaultModel;
    if (!model) {
      await release(begin.request_id, "model_not_configured");
      return json(503, { error: { code: "model_not_configured", message: "默认模型尚未配置。" } });
    }
    upstreamURL = chatEndpoint(baseURL);
    upstreamBody = { ...body, model };
    // Streaming is a client decision.
    upstreamBody.stream = body.stream !== false;
    if (upstreamBody.stream) {
      upstreamBody.stream_options = {
        ...(typeof body.stream_options === "object" ? body.stream_options : {}),
        include_usage: true,
      };
    }
  }

  // Call upstream.
  let upstream: Response;
  try {
    upstream = await fetch(upstreamURL, {
      method: "POST",
      headers,
      body: JSON.stringify(upstreamBody),
      signal: request.signal,
    });
  } catch (error) {
    if (request.signal.aborted) {
      await settle(begin.request_id, false, null, "client_cancelled");
      throw error;
    }
    await release(begin.request_id, "upstream_network_error");
    return json(502, { error: { code: "upstream_network_error", message: "暂时无法连接 AI 服务。" } });
  }

  const providerRequestID = upstream.headers.get("x-request-id") ?? upstream.headers.get("request-id");

  if (!upstream.ok) {
    const details = (await upstream.text()).slice(0, 1000);
    console.error("everly_upstream_rejected", {
      request_id: begin.request_id,
      provider_request_id: providerRequestID,
      status: upstream.status,
      details,
    });
    await release(begin.request_id, "upstream_rejected");
    return json(502, { error: { code: "upstream_rejected", message: "AI 服务拒绝了这次请求。" } });
  }

  const responseHeaders = {
    ...corsHeaders,
    "content-type": upstream.headers.get("content-type") ??
      (upstreamBody.stream ? "text/event-stream" : "application/json"),
    "cache-control": "no-store",
    "x-everly-request-id": requestKey,
  };

  // Image (or non-streaming JSON): buffer, settle, forward.
  if (capability === "image" || upstreamBody.stream !== true) {
    const bytes = new Uint8Array(await upstream.arrayBuffer());
    await settle(begin.request_id, true, providerRequestID, null);
    return new Response(bytes, { status: 200, headers: responseHeaders });
  }

  // Streaming: forward chunks, harvest usage, settle at the end.
  const reader = upstream.body!.getReader();
  const decoder = new TextDecoder();
  const usage = { input: 0, output: 0 };
  const parseState = { text: "" };
  const stream = new ReadableStream<Uint8Array>({
    async pull(controller) {
      try {
        const next = await reader.read();
        if (next.done) {
          const tail = decoder.decode();
          if (tail) consumeSSEText(tail + "\n", usage, parseState);
          await settle(begin.request_id, true, providerRequestID, null);
          controller.close();
          return;
        }
        consumeSSEText(decoder.decode(next.value, { stream: true }), usage, parseState);
        controller.enqueue(next.value);
      } catch (error) {
        await settle(begin.request_id, false, providerRequestID, "stream_interrupted");
        controller.error(error);
      }
    },
    async cancel() {
      await reader.cancel().catch(() => undefined);
      await settle(begin.request_id, false, providerRequestID, "client_cancelled");
    },
  });

  return new Response(stream, { status: 200, headers: responseHeaders });
});
