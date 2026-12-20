import test from "node:test";
import assert from "node:assert/strict";
import worker from "../src/index.mjs";

function envFor(pairResponse = Response.json({ ok: true, accessToken: "a".repeat(64), inviteUri: "termai://pair?data=valid" })) {
  const calls = [];
  const IP_RATE_LIMITER = {
    idFromName: (name) => name,
    get: () => ({
      fetch: async (request) => {
        calls.push({ type: "rate", ip: request.headers.get("X-TermAI-Client-IP") });
        return new Response(null, { status: 204 });
      },
    }),
  };
  const PAIRING_BROKER = {
    idFromName: (name) => name,
    get: () => ({
      fetch: async (request) => {
        calls.push({ type: "pair", url: request.url, body: await request.text() });
        return pairResponse;
      },
    }),
  };
  return { env: { IP_RATE_LIMITER, PAIRING_BROKER }, calls };
}

test("POST /v1/pair applies the IP limiter and returns no-store pairing data", async () => {
  const { env, calls } = envFor();
  const response = await worker.fetch(new Request("https://relay.example/v1/pair", {
    method: "POST",
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "203.0.113.10" },
    body: JSON.stringify({ code: "123456" }),
  }), env);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("cache-control"), "no-store");
  assert.equal(response.headers.get("pragma"), "no-cache");
  assert.equal((await response.json()).accessToken, "a".repeat(64));
  assert.deepEqual(calls, [
    { type: "rate", ip: "203.0.113.10" },
    { type: "pair", url: "https://pairing-broker.internal/internal/pair", body: '{"code":"123456"}' },
  ]);
});

test("POST /v1/pair rejects invalid codes without reaching the broker", async () => {
  const { env, calls } = envFor();
  const response = await worker.fetch(new Request("https://relay.example/v1/pair", {
    method: "POST",
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "203.0.113.11" },
    body: JSON.stringify({ code: "12345" }),
  }), env);
  assert.equal(response.status, 400);
  assert.equal(calls.some((call) => call.type === "pair"), false);
});

test("POST /v1/pair fails closed when the shared IP limiter rejects", async () => {
  const { env } = envFor();
  env.IP_RATE_LIMITER.get = () => ({ fetch: async () => new Response("rate_limited", { status: 429 }) });
  const response = await worker.fetch(new Request("https://relay.example/v1/pair", {
    method: "POST",
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "203.0.113.12" },
    body: JSON.stringify({ code: "123456" }),
  }), env);
  assert.equal(response.status, 429);
});
