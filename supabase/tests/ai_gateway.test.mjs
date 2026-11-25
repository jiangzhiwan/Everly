// Run with Node 24+: node --test supabase/tests/ai_gateway.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";

let handle;
const secrets = new Map([
  ["SUPABASE_URL", "https://auth.example.test"],
  ["SUPABASE_ANON_KEY", "fake-public"],
  ["SUPABASE_SERVICE_ROLE_KEY", "fake-service"],
  ["OPENAI_COMPATIBLE_BASE_URL", "https://provider.example.test/v1/chat/completions"],
  ["OPENAI_COMPATIBLE_KEY", "fake-provider"],
  ["OPENAI_COMPATIBLE_MODEL", "cloud-chat"],
  ["OPENAI_COMPATIBLE_VISION_MODEL", "cloud-vision"],
]);
globalThis.Deno = { env: { get: (key) => secrets.get(key) }, serve: (handler) => { handle = handler; } };
await import("../functions/ai-gateway/index.ts");

const delta = 'data: {"choices":[{"delta":{"content":"hello"}}]}\r\n\r\n';
const encoder = new TextEncoder();
function stream(chunks) {
  return new Response(new ReadableStream({
    start(controller) {
      for (const chunk of chunks) controller.enqueue(encoder.encode(chunk));
      controller.close();
    },
  }), { headers: { "content-type": "text/event-stream" } });
}

function mockFetch({ chunks = [delta, "data: [DONE]\n\n"], rejectBegin, rejectSettle = false, waitForSettlement } = {}) {
  const calls = [];
  globalThis.fetch = async (url, options) => {
    const { hostname, pathname } = new URL(url);
    if (pathname === "/auth/v1/user") return Response.json({ id: "test-account" });
    const body = JSON.parse(options.body);
    if (pathname.endsWith("/cloud_begin_ai_request")) {
      calls.push(["reserve", body.p_capability, body.p_request_key]);
      return rejectBegin ? Response.json({ message: rejectBegin }, { status: 400 })
        : Response.json({ request_id: "test-reservation" });
    }
    if (pathname.endsWith("/cloud_settle_ai_request")) {
      calls.push(["settle", body.p_succeeded]);
      await waitForSettlement;
      return rejectSettle ? Response.json({ message: "database unavailable" }, { status: 500 })
        : Response.json({ status: "succeeded" });
    }
    if (pathname.endsWith("/cloud_release_ai_request")) {
      calls.push(["release", body.p_error_code]);
      return new Response(null, { status: 204 });
    }
    assert.equal(hostname, "provider.example.test");
    assert.equal(pathname, "/v1/chat/completions");
    assert.equal(options.headers.authorization, "Bearer fake-provider");
    calls.push(["upstream", body.model]);
    return stream(chunks);
  };
  return calls;
}

function request(content = "Hi") {
  return handle(new Request("https://gateway.example.test/ai-gateway?cap=chat", {
    method: "POST",
    headers: { authorization: "Bearer fake-user", "x-everly-request-id": "test-request-key" },
    body: JSON.stringify({ messages: [{ role: "user", content }] }),
  }));
}

test("split SSE reaches the configured provider, and DONE follows commit", async () => {
  let commit;
  const waitForSettlement = new Promise((resolve) => { commit = resolve; });
  const calls = mockFetch({ chunks: [": keepalive\r\n\r\nda", delta.slice(2), "data: [DONE]\n\n"], waitForSettlement });
  const response = await request();
  const reader = response.body.getReader();
  assert.match(new TextDecoder().decode((await reader.read()).value), /hello/);
  const next = reader.read();
  assert.equal(await Promise.race([next.then(() => "early"), Promise.resolve("pending")]), "pending");
  assert.deepEqual(calls, [["reserve", "chat", "test-request-key"], ["upstream", "cloud-chat"], ["settle", true]]);
  commit();
  assert.match(new TextDecoder().decode((await next).value), /\[DONE\]/);
  assert.equal((await reader.read()).done, true);
});

test("a visual prompt declared as chat is billed as vision", async () => {
  const calls = mockFetch();
  const response = await request([{ type: "image_url", image_url: { url: "data:image/png;base64,YQ==" } }]);
  assert.match(await response.text(), /\[DONE\]/);
  assert.deepEqual(calls.slice(0, 2), [["reserve", "vision", "test-request-key"], ["upstream", "cloud-vision"]]);
});

test("truncation and settlement failure never emit a success marker", async () => {
  for (const options of [{ chunks: [delta] }, { rejectSettle: true }]) {
    const calls = mockFetch(options);
    const response = await request();
    const result = await response.text();
    assert.doesNotMatch(result, /\[DONE\]/);
    assert.match(result, /stream_failed/);
    assert.deepEqual(calls.at(-1), ["release", "stream_failed"]);
    assert.equal(calls.some(([action]) => action === "settle"), options.rejectSettle === true);
  }
});

test("missing cloud configuration and insufficient balance block upstream calls", async () => {
  const calls = mockFetch({ rejectBegin: "insufficient_credits" });
  const key = secrets.get("OPENAI_COMPATIBLE_KEY");
  secrets.delete("OPENAI_COMPATIBLE_KEY");
  try {
    assert.equal((await request()).status, 503);
    assert.deepEqual(calls, []);
  } finally {
    secrets.set("OPENAI_COMPATIBLE_KEY", key);
  }
  assert.equal((await request()).status, 402);
  assert.deepEqual(calls, [["reserve", "chat", "test-request-key"]]);
});
