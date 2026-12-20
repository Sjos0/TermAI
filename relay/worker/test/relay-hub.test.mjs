import test from "node:test";
import assert from "node:assert/strict";
import { RelayHub, relayLimits } from "../src/relay-hub.mjs";

class FakeStorage {
  values = new Map();
  async get(key) { return this.values.get(key); }
  async put(key, value) { this.values.set(key, value); }
  async delete(key) { return this.values.delete(key); }
}

class FakeSocket {
  readyState = 1;
  sent = [];
  closed = null;
  attachment = {};
  serializeAttachment(value) { this.attachment = structuredClone(value); }
  deserializeAttachment() { return structuredClone(this.attachment); }
  send(value) { this.sent.push(value); }
  close(code, reason) { this.readyState = 3; this.closed = { code, reason }; }
}

function setup() {
  const state = {
    storage: new FakeStorage(),
    sockets: [],
    getWebSockets() { return this.sockets.filter((socket) => socket.readyState === 1); },
    acceptWebSocket(socket) { this.sockets.push(socket); },
  };
  const brokerCalls = [];
  const brokerNamespace = {
    idFromName: (name) => name,
    get: () => ({
      fetch: async (request) => {
        brokerCalls.push({ url: request.url, body: await request.text() });
        return new Response(null, { status: 204 });
      },
    }),
  };
  const hub = new RelayHub(state, {
    RELAY_CONNECTOR_TOKEN: "connector-secret-test",
    PAIRING_BROKER: brokerNamespace,
  });
  const connector = new FakeSocket();
  connector.serializeAttachment({
    role: "pending", gatewayId: "gw_test_12345678", ip: "127.0.0.1",
    messageWindowAt: Date.now(), messageCount: 0,
  });
  state.sockets.push(connector);
  return { hub, state, connector, brokerCalls };
}

test("connector must authenticate before it can register grants", async () => {
  const { hub, connector, state } = setup();
  await hub.webSocketMessage(connector, JSON.stringify({ type: "connector.auth", token: "wrong", gatewayId: "gw_test_12345678", capabilities: ["pair-code"] }));
  assert.equal(connector.closed.code, 1008);
  assert.equal(state.storage.values.size, 0);
});

test("one-time grant is hashed, consumed once, and never persisted in plaintext", async () => {
  const { hub, connector, state } = setup();
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "connector.auth", token: "connector-secret-test", gatewayId: "gw_test_12345678", capabilities: ["pair-code"],
  }));
  assert.equal(connector.sent.at(-1).includes("connector.ready"), true);

  const grant = "a".repeat(43);
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "grant.register", grant, expiresAt: Date.now() + 60_000, requestId: "g1",
  }));
  assert.equal(connector.sent.at(-1).includes("grant.registered"), true);
  assert.equal([...state.storage.values.keys()].some((key) => key.includes(grant)), false);

  const client = new FakeSocket();
  client.serializeAttachment({ role: "pending", ip: "203.0.113.10", messageWindowAt: Date.now(), messageCount: 0 });
  state.sockets.push(client);
  await hub.webSocketMessage(client, JSON.stringify({ type: "client.auth", grant }));
  assert.equal(client.closed, null);
  assert.match(client.sent.at(-1), /client.ready/);
  assert.match(connector.sent.at(-1), /client.connected/);

  client.close(1000, "client_left");
  await hub.webSocketClose(client, 1000, "client_left");
  const second = new FakeSocket();
  second.serializeAttachment({ role: "pending", ip: "203.0.113.11", messageWindowAt: Date.now(), messageCount: 0 });
  state.sockets.push(second);
  await hub.webSocketMessage(second, JSON.stringify({ type: "client.auth", grant }));
  assert.equal(second.closed.code, 1008);
  assert.equal(second.closed.reason, "grant_invalid_or_expired");
});

test("expired grants are rejected", async () => {
  const { hub, connector, state } = setup();
  await hub.webSocketMessage(connector, JSON.stringify({ type: "connector.auth", token: "connector-secret-test", gatewayId: "gw_test_12345678", capabilities: ["pair-code"] }));
  const grant = "b".repeat(43);
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "grant.register", grant, expiresAt: Date.now() + 60_000,
  }));
  const key = [...state.storage.values.keys()][0];
  await state.storage.put(key, { expiresAt: Date.now() - 1 });
  const client = new FakeSocket();
  client.serializeAttachment({ role: "pending", ip: "203.0.113.12" });
  state.sockets.push(client);
  await hub.webSocketMessage(client, JSON.stringify({ type: "client.auth", grant }));
  assert.equal(client.closed.reason, "grant_invalid_or_expired");
});

test("client is rejected while connector is offline", async () => {
  const { hub, connector, state } = setup();
  connector.close(1000, "offline");
  const client = new FakeSocket();
  client.serializeAttachment({ role: "pending", ip: "203.0.113.13" });
  state.sockets.push(client);
  await hub.webSocketMessage(client, JSON.stringify({ type: "client.auth", grant: "c".repeat(43) }));
  assert.equal(client.closed.reason, "gateway_offline");
});

test("invalid and oversized frames fail closed", async () => {
  const { hub, connector } = setup();
  await hub.webSocketMessage(connector, new Uint8Array(relayLimits.maxFrameBytes + 1));
  assert.equal(connector.closed.code, 1009);
});

test("connection rate limit is enforced per IP", () => {
  const { hub } = setup();
  const now = Date.now();
  for (let attempt = 0; attempt < relayLimits.ipConnectionLimit; attempt += 1) {
    assert.equal(hub.allowConnection("198.51.100.2", now), true);
  }
  assert.equal(hub.allowConnection("198.51.100.2", now), false);
});

test("only one of two concurrently authenticated clients may own the gateway session", async () => {
  const { hub, connector, state } = setup();
  await hub.webSocketMessage(connector, JSON.stringify({ type: "connector.auth", token: "connector-secret-test", gatewayId: "gw_test_12345678", capabilities: ["pair-code"] }));

  const grants = ["d".repeat(43), "e".repeat(43)];
  for (const grant of grants) {
    await hub.webSocketMessage(connector, JSON.stringify({
      type: "grant.register", grant, expiresAt: Date.now() + 60_000,
    }));
  }
  const makeClient = (ip) => {
    const client = new FakeSocket();
    client.serializeAttachment({ role: "pending", ip, messageWindowAt: Date.now(), messageCount: 0 });
    state.sockets.push(client);
    return client;
  };
  const first = makeClient("203.0.113.20");
  const second = makeClient("203.0.113.21");

  const storageGet = state.storage.get.bind(state.storage);
  let reads = 0;
  let releaseReads;
  const bothRead = new Promise((resolve) => { releaseReads = resolve; });
  state.storage.get = async (key) => {
    const entry = await storageGet(key);
    reads += 1;
    if (reads === 2) releaseReads();
    await bothRead;
    return entry;
  };

  await Promise.all([
    hub.webSocketMessage(first, JSON.stringify({ type: "client.auth", grant: grants[0] })),
    hub.webSocketMessage(second, JSON.stringify({ type: "client.auth", grant: grants[1] })),
  ]);
  assert.equal(first.attachment.role, "client");
  assert.equal(first.closed, null);
  assert.equal(second.closed.code, 4002);
  assert.equal(second.closed.reason, "client_already_connected");
  assert.equal(first.readyState, 1);
  assert.equal(hub.getSocket("client"), first);
});

test("relay accepts the configured maximum frame in either direction and rejects one byte over", async () => {
  const { hub, state, connector } = setup();
  const client = new FakeSocket();
  connector.serializeAttachment({ role: "connector", ip: "127.0.0.1", messageWindowAt: Date.now(), messageCount: 0 });
  client.serializeAttachment({ role: "client", ip: "203.0.113.22", messageWindowAt: Date.now(), messageCount: 0 });
  state.sockets.push(client);

  const maxFrame = new Uint8Array(relayLimits.maxFrameBytes);
  await hub.webSocketMessage(connector, maxFrame);
  assert.equal(client.sent.at(-1).byteLength, relayLimits.maxFrameBytes);
  await hub.webSocketMessage(client, maxFrame);
  assert.equal(connector.sent.at(-1).byteLength, relayLimits.maxFrameBytes);

  const oversized = new Uint8Array(relayLimits.maxFrameBytes + 1);
  await hub.webSocketMessage(connector, oversized);
  assert.equal(connector.closed.code, 1009);
});


test("authenticated connector registers a session with the pairing broker", async () => {
  const { hub, connector, brokerCalls } = setup();
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "connector.auth", token: "connector-secret-test", gatewayId: "gw_test_12345678", capabilities: ["pair-code"],
  }));
  assert.equal(connector.attachment.role, "connector");
  assert.equal(connector.attachment.supportsCodePairing, true);
  assert.match(connector.attachment.sessionId, /^[0-9a-f-]{36}$/i);
  assert.equal(brokerCalls.length, 1);
  assert.equal(new URL(brokerCalls[0].url).pathname, "/internal/register");
  assert.equal(JSON.parse(brokerCalls[0].body).gatewayId, "gw_test_12345678");
});

test("internal code pairing forwards the six-digit code and returns the connector result", async () => {
  const { hub, connector } = setup();
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "connector.auth", token: "connector-secret-test", gatewayId: "gw_test_12345678", capabilities: ["pair-code"],
  }));

  const responsePromise = hub.fetch(new Request(
    "https://relay-hub.internal/internal/pair?gateway_id=gw_test_12345678",
    { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ code: "123456" }) },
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

test("internal code pairing rejects malformed codes before contacting connector", async () => {
  const { hub, connector } = setup();
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "connector.auth", token: "connector-secret-test", gatewayId: "gw_test_12345678", capabilities: ["pair-code"],
  }));
  const response = await hub.fetch(new Request(
    "https://relay-hub.internal/internal/pair?gateway_id=gw_test_12345678",
    { method: "POST", body: JSON.stringify({ code: "12345" }) },
  ));
  assert.equal(response.status, 400);
  assert.equal(connector.sent.length, 1);
});


test("connector can revoke an unused one-time grant after a failed code exchange", async () => {
  const { hub, connector, state } = setup();
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "connector.auth", token: "connector-secret-test", gatewayId: "gw_test_12345678", capabilities: ["pair-code"],
  }));
  const grant = "c".repeat(43);
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "grant.register", grant, expiresAt: Date.now() + 60_000, requestId: "grant-register",
  }));
  const key = [...state.storage.values.keys()].find((value) => value.startsWith("grant:"));
  assert.ok(key);
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "grant.revoke", grant, requestId: "grant-revoke",
  }));
  assert.equal(state.storage.values.has(key), false);
  assert.equal(JSON.parse(connector.sent.at(-1)).type, "grant.revoked");
});


test("legacy connector remains available for QR grants but is rejected for code-only pairing", async () => {
  const { hub, connector, brokerCalls } = setup();
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "connector.auth", token: "connector-secret-test", gatewayId: "gw_test_12345678",
  }));
  assert.equal(connector.attachment.role, "connector");
  assert.equal(connector.attachment.supportsCodePairing, false);
  assert.equal(JSON.parse(brokerCalls[0].body).supportsCodePairing, false);
  const response = await hub.fetch(new Request(
    "https://relay-hub.internal/internal/pair?gateway_id=gw_test_12345678",
    { method: "POST", body: JSON.stringify({ code: "123456" }) },
  ));
  assert.equal(response.status, 426);
  assert.equal((await response.json()).error, "connector_upgrade_required");
});
