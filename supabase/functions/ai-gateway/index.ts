/** OpenAI-compatible gateway with per-call credit reservation and settlement. */
import { authenticatedUser, chatEndpoint, corsHeaders, env, imageEndpoint, json, serviceRPC } from "../_shared/shared.ts";

type BeginResult = { request_id: string };
type ObjectValue = Record<string, unknown>;
const maxRequestBytes = 12 * 1024 * 1024;
const maxStreamBytes = 8 * 1024 * 1024;
const maxJSONBytes = 32 * 1024 * 1024;
const encoder = new TextEncoder();

function object(value: unknown): ObjectValue | undefined {
  return value !== null && typeof value === "object" && !Array.isArray(value) ? value as ObjectValue : undefined;
}

function failure(status: number, code: string): Response {
  return json(status, { error: { code } });
}

function beginError(error: unknown): Response {
  const message = error instanceof Error ? error.message : "";
  if (message.includes("insufficient_credits")) return failure(402, "insufficient_credits");
  if (message.includes("duplicate_request_key")) return failure(409, "duplicate_request");
  if (message.includes("authentication_required")) return failure(401, "authentication_required");
  return failure(500, "gateway_error");
}

async function settle(requestID: string, succeeded: boolean, providerID: string | null, errorCode: string | null) {
  const result = await serviceRPC<{ status: string }>("cloud_settle_ai_request", {
    p_request_id: requestID,
    p_succeeded: succeeded,
    p_provider_request_id: providerID,
    p_error_code: errorCode,
  });
  if (succeeded && result?.status !== "succeeded") throw new Error("settlement_not_committed");
}

async function release(requestID: string, code: string) {
  try {
    await serviceRPC("cloud_release_ai_request", { p_request_id: requestID, p_error_code: code });
  } catch {
    console.error("everly_release_failed", { request_id: requestID, code });
  }
}

async function readBounded(body: ReadableStream<Uint8Array> | null, limit: number): Promise<string> {
  if (!body) throw new Error("empty_body");
  const reader = body.getReader();
  const decoder = new TextDecoder();
  const parts: string[] = [];
  let size = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) return parts.join("") + decoder.decode();
      size += value.byteLength;
      if (size > limit) throw new Error("body_too_large");
      parts.push(decoder.decode(value, { stream: true }));
    }
  } catch (error) {
    await reader.cancel().catch(() => undefined);
    throw error;
  } finally {
    reader.releaseLock();
  }
}

function upstreamEndpoint(capability: string): string {
  const base = new URL(env("OPENAI_COMPATIBLE_BASE_URL").trim());
  if (base.protocol !== "https:" || base.username || base.password || base.search || base.hash) {
    throw new Error("invalid_upstream_url");
  }
  const url = base.href.replace(/\/+$/, "");
  const root = url.replace(/\/(?:chat\/completions|images\/generations)$/i, "");
  if (root !== url) return capability === "image" ? root + "/images/generations" : root + "/chat/completions";
  return capability === "image" ? imageEndpoint(url) : chatEndpoint(url);
}

function firstChoice(value: ObjectValue | undefined): ObjectValue | undefined {
  return Array.isArray(value?.choices) ? object(value.choices[0]) : undefined;
}

function isUsableJSON(value: ObjectValue | undefined, capability: string): boolean {
  if (!value || value.error) return false;
  if (capability === "image") {
    const image = Array.isArray(value.data) ? object(value.data[0])?.b64_json : undefined;
    if (typeof image !== "string" || !image) return false;
    try { return atob(image).length > 0; } catch { return false; }
  }
  const text = object(firstChoice(value)?.message)?.content;
  return typeof text === "string" && text.trim().length > 0;
}

function billableStream(
  upstream: ReadableStream<Uint8Array>, requestID: string, providerID: string | null, signal: AbortSignal,
): ReadableStream<Uint8Array> {
  const reader = upstream.getReader();
  const decoder = new TextDecoder();
  let remaining = "";
  let pendingData: string[] = [];
  let totalBytes = 0;
  let receivedText = false;
  let finished = false;
  let sawEnd = false;
  let sawFinishReason = false;

  function acceptLine(line: string, controller: ReadableStreamDefaultController<Uint8Array>) {
    if (line.endsWith("\r")) line = line.slice(0, -1);
    if (line.startsWith("data:")) pendingData.push(line.slice(5).trimStart());
    if (line !== "" || pendingData.length === 0) return false;
    const payload = pendingData.join("\n").trim();
    pendingData = [];
    if (payload === "[DONE]") {
      sawEnd = true;
      return false;
    }
    const event = object(JSON.parse(payload));
    if (!event || event.error) throw new Error("upstream_stream_error");
    const choice = firstChoice(event);
    const text = object(choice?.delta)?.content;
    if (typeof text === "string" && text.trim()) receivedText = true;
    if (typeof choice?.finish_reason === "string" && choice.finish_reason) sawFinishReason = true;
    controller.enqueue(encoder.encode("data: " + JSON.stringify(event) + "\n\n"));
    return true;
  }

  return new ReadableStream({
    async pull(controller) {
      try {
        for (;;) {
          const { done, value } = await reader.read();
          if (finished) return;
          if (!done) {
            totalBytes += value.byteLength;
            if (totalBytes > maxStreamBytes) throw new Error("upstream_stream_too_large");
          }
          remaining += done ? decoder.decode() + "\n\n" : decoder.decode(value, { stream: true });
          let forwardedEvent = false;
          let start = 0;
          for (let end = remaining.indexOf("\n", start); end >= 0; end = remaining.indexOf("\n", start)) {
            if (acceptLine(remaining.slice(start, end), controller)) forwardedEvent = true;
            start = end + 1;
            if (sawEnd) break;
          }
          remaining = remaining.slice(start);
          if (!sawEnd && !done) {
            if (forwardedEvent) return;
            continue;
          }
          if (!receivedText || (!sawEnd && !sawFinishReason)) throw new Error("incomplete_upstream_stream");
          if (signal.aborted) throw new Error("client_cancelled");
          await settle(requestID, true, providerID, null);
          if (finished) return;
          finished = true;
          controller.enqueue(encoder.encode("data: [DONE]\n\n"));
          controller.close();
          if (!done) await reader.cancel().catch(() => undefined);
          return;
        }
      } catch {
        if (finished) return;
        const code = signal.aborted ? "client_cancelled" : "stream_failed";
        await release(requestID, code);
        if (finished) return;
        finished = true;
        controller.enqueue(encoder.encode("data: " + JSON.stringify({ error: { code } }) + "\n\n"));
        controller.close();
        await reader.cancel().catch(() => undefined);
      }
    },
    async cancel() {
      if (finished) return;
      finished = true;
      await Promise.all([reader.cancel().catch(() => undefined), release(requestID, "client_cancelled")]);
    },
  });
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: corsHeaders });
  if (request.method !== "POST") return failure(405, "method_not_allowed");
  if (Number(request.headers.get("content-length")) > maxRequestBytes) return failure(413, "request_too_large");
  let user: Awaited<ReturnType<typeof authenticatedUser>>;
  try {
    user = await authenticatedUser(request);
  } catch {
    return failure(502, "authentication_unavailable");
  }
  if (!user) return failure(401, "authentication_required");

  let body: ObjectValue | undefined;
  try {
    body = object(JSON.parse(await readBounded(request.body, maxRequestBytes)));
  } catch (error) {
    return error instanceof Error && error.message === "body_too_large"
      ? failure(413, "request_too_large") : failure(400, "invalid_json");
  }
  if (!body) return failure(400, "invalid_json");
  const requestedCapability = new URL(request.url).searchParams.get("cap") ?? "chat";
  if (!["chat", "vision", "image"].includes(requestedCapability)) return failure(400, "invalid_capability");
  const messages = Array.isArray(body.messages) ? body.messages : [];
  const hasImage = messages.some((message) => {
    const content = object(message)?.content;
    return Array.isArray(content) && content.some((part) => object(part)?.type === "image_url");
  });
  const capability = requestedCapability === "chat" && hasImage ? "vision" : requestedCapability;
  const isImage = capability === "image";
  const prompt = typeof body.prompt === "string" ? body.prompt.trim() : "";
  if (isImage ? !prompt : messages.length === 0) return failure(400, isImage ? "prompt_required" : "messages_required");

  let endpoint: string;
  let key: string;
  let defaultModel: string;
  try {
    endpoint = upstreamEndpoint(capability);
    key = env("OPENAI_COMPATIBLE_KEY").trim();
    const chatModel = Deno.env.get("OPENAI_COMPATIBLE_MODEL")?.trim();
    defaultModel = (isImage ? Deno.env.get("OPENAI_COMPATIBLE_IMAGE_MODEL")?.trim()
      : capability === "vision" ? Deno.env.get("OPENAI_COMPATIBLE_VISION_MODEL")?.trim() || chatModel : chatModel) ?? "";
    if (!key) throw new Error("missing_upstream_configuration");
  } catch {
    return failure(503, "upstream_not_configured");
  }
  const modelOverride = typeof body.model === "string" ? body.model.trim() : "";
  const model = modelOverride || defaultModel;
  if (!model) return failure(503, "upstream_not_configured");
  const stream = !isImage && body.stream !== false;
  const upstreamBody = isImage
    ? { model, prompt, n: 1, size: typeof body.size === "string" ? body.size : "1024x1024", response_format: "b64_json" }
    : { model, messages, stream };
  const rawRequestID = request.headers.get("x-everly-request-id") ?? "";
  const requestKey = /^[A-Za-z0-9:_-]{8,180}$/.test(rawRequestID) ? rawRequestID : crypto.randomUUID();
  if (request.signal.aborted) return failure(499, "client_cancelled");
  let begin: BeginResult;
  try {
    begin = await serviceRPC<BeginResult>("cloud_begin_ai_request", {
      p_user_id: user.id, p_capability: capability, p_request_key: requestKey,
    });
  } catch (error) {
    return beginError(error);
  }

  try {
    const upstream = await fetch(endpoint, {
      method: "POST",
      headers: { "content-type": "application/json", authorization: "Bearer " + key },
      body: JSON.stringify(upstreamBody),
      redirect: "error",
      signal: request.signal,
    });
    const providerID = upstream.headers.get("x-request-id") ?? upstream.headers.get("request-id");
    if (!upstream.ok) {
      await upstream.body?.cancel().catch(() => undefined);
      console.error("everly_upstream_rejected", { request_id: begin.request_id, status: upstream.status });
      await release(begin.request_id, "upstream_rejected");
      return failure(502, "upstream_rejected");
    }
    const responseHeaders = { ...corsHeaders, "cache-control": "no-store", "x-everly-request-id": requestKey };
    if (stream) {
      if (!upstream.body || !upstream.headers.get("content-type")?.toLowerCase().includes("text/event-stream")) {
        await upstream.body?.cancel().catch(() => undefined);
        await release(begin.request_id, "invalid_upstream_stream");
        return failure(502, "invalid_upstream_stream");
      }
      return new Response(billableStream(upstream.body, begin.request_id, providerID, request.signal), {
        headers: { ...responseHeaders, "content-type": "text/event-stream; charset=utf-8" },
      });
    }
    const result = await readBounded(upstream.body, maxJSONBytes);
    if (!isUsableJSON(object(JSON.parse(result)), capability)) throw new Error("invalid_upstream_response");
    if (request.signal.aborted) throw new Error("client_cancelled");
    await settle(begin.request_id, true, providerID, null);
    return new Response(result, { headers: { ...responseHeaders, "content-type": "application/json" } });
  } catch {
    const code = request.signal.aborted ? "client_cancelled" : "gateway_request_failed";
    await release(begin.request_id, code);
    return failure(request.signal.aborted ? 499 : 502, code);
  }
});
