import test from "node:test";
import assert from "node:assert/strict";
import { RelayHub } from "../src/relay-hub.mjs";

class FakeSocket {
  readyState = 1;
  sent = [];
  attachment = null;
  serializeAttachment(value) { this.attachment = structuredClone(value); }
  deserializeAttachment() { return this.attachment; }
  send(value) { this.sent.push(value); }
  close(code, reason) { this.readyState = 3; this.closeCode = code; this.closeReason = reason; }
}

class FakeStorage {
  values = new Map();
  async get(key) { return this.values.get(key); }
  async put(key, value) { this.values.set(key, structuredClone(value)); }
  async delete(key) { this.values.delete(key); }
}

function setup({ codePairing = true, connectorOnline = true } = {}) {
  const state = {
    sockets: [],
    storage: new FakeStorage(),
    getWebSockets() { return this.sockets.filter((socket) => socket.readyState === 1); },
    acceptWebSocket(socket) { this.sockets.push(socket); },
  };
  const brokerCalls = [];
  const PAIRING_BROKER = {
    idFromName: (name) => name,
    get: () => ({
      fetch: async (request) => {
        brokerCalls.push({ path: new URL(request.url).pathname, body: await request.text() });
        return new Response(null, { status: 204 });
      },
    }),
  };
  const hub = new RelayHub(state, {
    RELAY_CONNECTOR_TOKEN: "connector-secret",
    PAIRING_BROKER,
  });
  const connector = new FakeSocket();
  if (connectorOnline) {
    connector.serializeAttachment({
      role: "pending",
      gatewayId: "gw_pair_test_123",
      ip: "203.0.113.10",
      messageWindowAt: Date.now(),
      messageCount: 0,
    });
    state.sockets.push(connector);
  }
  return { hub, state, connector, brokerCalls, codePairing };
}

async function authenticate(hub, connector, codePairing = true) {
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "connector.auth",
    token: "connector-secret",
    gatewayId: "gw_pair_test_123",
    ...(codePairing ? { capabilities: ["pair-code"] } : {}),
  }));
}

test("RelayHub forwards a six-digit code and returns the connector token plus invite", async () => {
  const { hub, connector, brokerCalls } = setup();
  await authenticate(hub, connector, true);
  assert.equal(connector.attachment.role, "connector");
  assert.equal(connector.attachment.supportsCodePairing, true);
  assert.equal(brokerCalls[0].path, "/internal/register");

  const responsePromise = hub.fetch(new Request(
    "https://relay-hub.internal/internal/pair?gateway_id=gw_pair_test_123",
    {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ code: "123456" }),
    },
  ));
  await new Promise((resolve) => setImmediate(resolve));
  const request = JSON.parse(connector.sent.at(-1));
  assert.equal(request.type, "pairing.request");
  assert.equal(request.code, "123456");

  await hub.webSocketMessage(connector, JSON.stringify({
    type: "pairing.result",
    requestId: request.requestId,
    ok: true,
    accessToken: "a".repeat(64),
    inviteUri: "termai://pair?data=opaque",
  }));

  const response = await responsePromise;
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("cache-control"), "no-store");
  const result = await response.json();
  assert.equal(result.accessToken, "a".repeat(64));
  assert.equal(result.inviteUri, "termai://pair?data=opaque");
});

test("RelayHub rejects a legacy connector for code-only pairing but keeps it authenticated", async () => {
  const { hub, connector } = setup();
  await authenticate(hub, connector, false);
  assert.equal(connector.attachment.role, "connector");
  assert.equal(connector.attachment.supportsCodePairing, false);
  const response = await hub.fetch(new Request(
    "https://relay-hub.internal/internal/pair?gateway_id=gw_pair_test_123",
    { method: "POST", body: JSON.stringify({ code: "123456" }) },
  ));
  assert.equal(response.status, 426);
  assert.equal((await response.json()).error, "connector_upgrade_required");
});

test("RelayHub rejects malformed and offline code-pair requests without sending control frames", async () => {
  const { hub, connector } = setup();
  await authenticate(hub, connector, true);
  const malformed = await hub.fetch(new Request(
    "https://relay-hub.internal/internal/pair?gateway_id=gw_pair_test_123",
    { method: "POST", body: JSON.stringify({ code: "12x456" }) },
  ));
  assert.equal(malformed.status, 400);
  assert.equal(connector.sent.length, 1);

  const { hub: offlineHub } = setup({ connectorOnline: false });
  const offline = await offlineHub.fetch(new Request(
    "https://relay-hub.internal/internal/pair?gateway_id=gw_pair_test_123",
    { method: "POST", body: JSON.stringify({ code: "123456" }) },
  ));
  assert.equal(offline.status, 503);
  assert.equal((await offline.json()).error, "gateway_offline");
});
