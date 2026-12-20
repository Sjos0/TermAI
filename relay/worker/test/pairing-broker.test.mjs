import test from "node:test";
import assert from "node:assert/strict";
import { PairingBroker } from "../src/pairing-broker.mjs";

class FakeStorage {
  values = new Map();
  async get(key) { return this.values.get(key); }
  async put(key, value) { this.values.set(key, structuredClone(value)); }
}

function setup(statuses = {}, pairResponses = {}) {
  const storage = new FakeStorage();
  const calls = [];
  const namespace = {
    idFromName: (name) => name,
    get: (id) => ({
      fetch: async (request) => {
        const url = new URL(typeof request === "string" ? request : request.url);
        calls.push({ id, path: url.pathname, body: typeof request === "string" ? "" : await request.text() });
        if (url.pathname === "/internal/status") {
          return Response.json({ connected: statuses[id] === true });
        }
        if (url.pathname === "/internal/pair") {
          return pairResponses[id] ?? Response.json({ ok: true, accessToken: "t".repeat(64), inviteUri: "termai://pair?data=valid" });
        }
        return new Response(null, { status: 404 });
      },
    }),
  };
  return {
    broker: new PairingBroker({ storage }, { RELAY_HUB: namespace }),
    storage,
    calls,
  };
}

async function register(
  broker,
  gatewayId,
  sessionId = "01234567-89ab-cdef-0123-456789abcdef",
  supportsCodePairing = true,
) {
  return broker.fetch(new Request("https://pairing-broker.internal/internal/register", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ gatewayId, sessionId, supportsCodePairing }),
  }));
}

test("pairing broker routes a valid code to the only online Gateway", async () => {
  const { broker, calls } = setup({ gw_one_12345678: true });
  await register(broker, "gw_one_12345678");
  const response = await broker.fetch(new Request("https://pairing-broker.internal/internal/pair", {
    method: "POST", body: JSON.stringify({ code: "123456" }),
  }));
  assert.equal(response.status, 200);
  const result = await response.json();
  assert.equal(result.accessToken, "t".repeat(64));
  const routed = calls.find((call) => call.path === "/internal/pair");
  assert.equal(routed.id, "gw_one_12345678");
  assert.equal(JSON.parse(routed.body).code, "123456");
});

test("pairing broker fails closed when no Gateway is online", async () => {
  const { broker } = setup({ gw_one_12345678: false });
  await register(broker, "gw_one_12345678");
  const response = await broker.fetch(new Request("https://pairing-broker.internal/internal/pair", {
    method: "POST", body: JSON.stringify({ code: "123456" }),
  }));
  assert.equal(response.status, 503);
  assert.equal((await response.json()).error, "gateway_offline");
});

test("pairing broker refuses ambiguous routing when multiple Gateways are online", async () => {
  const { broker } = setup({ gw_one_12345678: true, gw_two_12345678: true });
  await register(broker, "gw_one_12345678", "01234567-89ab-cdef-0123-456789abcdef");
  await register(broker, "gw_two_12345678", "11234567-89ab-cdef-0123-456789abcdef");
  const response = await broker.fetch(new Request("https://pairing-broker.internal/internal/pair", {
    method: "POST", body: JSON.stringify({ code: "123456" }),
  }));
  assert.equal(response.status, 409);
  assert.equal((await response.json()).error, "multiple_gateways_online");
});

test("unregister removes only the matching connector session", async () => {
  const { broker, storage } = setup({ gw_one_12345678: true });
  await register(broker, "gw_one_12345678", "01234567-89ab-cdef-0123-456789abcdef");
  await register(broker, "gw_one_12345678", "11234567-89ab-cdef-0123-456789abcdef");
  const response = await broker.fetch(new Request("https://pairing-broker.internal/internal/unregister", {
    method: "POST", body: JSON.stringify({
      gatewayId: "gw_one_12345678",
      sessionId: "01234567-89ab-cdef-0123-456789abcdef",
    }),
  }));
  assert.equal(response.status, 204);
  assert.deepEqual(await storage.get("active_gateways"), [{
    gatewayId: "gw_one_12345678",
    sessionId: "11234567-89ab-cdef-0123-456789abcdef",
    supportsCodePairing: true,
  }]);
});

test("pairing broker rejects malformed pairing codes", async () => {
  const { broker } = setup();
  const response = await broker.fetch(new Request("https://pairing-broker.internal/internal/pair", {
    method: "POST", body: JSON.stringify({ code: "abc123" }),
  }));
  assert.equal(response.status, 400);
  assert.equal((await response.json()).error, "invalid_pairing_code");
});


test("pairing broker applies a global attempt budget across client IPs", async () => {
  const { broker, calls } = setup({ gw_one_12345678: true }, {
    gw_one_12345678: Response.json({ error: "invalid_pairing_code" }, { status: 401 }),
  });
  await register(broker, "gw_one_12345678");
  let last;
  for (let i = 0; i < 21; i += 1) {
    last = await broker.fetch(new Request("https://pairing-broker.internal/internal/pair", {
      method: "POST", body: JSON.stringify({ code: "123456" }),
    }));
  }
  assert.equal(last.status, 429);
  assert.equal((await last.json()).error, "pairing_rate_limited");
  assert.equal(calls.filter((call) => call.path === "/internal/pair").length, 20);
});


test("pairing broker asks legacy connectors to upgrade instead of timing out", async () => {
  const { broker, calls } = setup({ gw_one_12345678: true });
  await register(broker, "gw_one_12345678", "01234567-89ab-cdef-0123-456789abcdef", false);
  const response = await broker.fetch(new Request("https://pairing-broker.internal/internal/pair", {
    method: "POST", body: JSON.stringify({ code: "123456" }),
  }));
  assert.equal(response.status, 426);
  assert.equal((await response.json()).error, "connector_upgrade_required");
  assert.equal(calls.some((call) => call.path === "/internal/pair"), false);
});
