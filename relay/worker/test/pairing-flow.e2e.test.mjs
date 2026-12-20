import test from "node:test";
import assert from "node:assert/strict";
import worker from "../src/index.mjs";
import { PairingBroker } from "../src/pairing-broker.mjs";
import { RelayHub } from "../src/relay-hub.mjs";

class FakeStorage {
  values = new Map();
  async get(key) { return this.values.get(key); }
  async put(key, value) { this.values.set(key, structuredClone(value)); }
  async delete(key) { this.values.delete(key); }
}

class FakeSocket {
  readyState = 1;
  sent = [];
  attachment = {};
  closed = null;
  serializeAttachment(value) { this.attachment = structuredClone(value); }
  deserializeAttachment() { return structuredClone(this.attachment); }
  send(value) {
    this.sent.push(value);
    const frame = typeof value === "string" ? JSON.parse(value) : null;
    if (frame?.type === "pairing.request") {
      queueMicrotask(() => this.onPairingRequest?.(frame));
    }
  }
  close(code, reason) {
    this.readyState = 3;
    this.closed = { code, reason };
  }
}

function namespace(resolve) {
  return {
    idFromName: (name) => name,
    get: (id) => resolve(id),
  };
}

function setup() {
  const hubState = {
    storage: new FakeStorage(),
    sockets: [],
    getWebSockets() { return this.sockets.filter((socket) => socket.readyState === 1); },
    acceptWebSocket(socket) { this.sockets.push(socket); },
  };
  const brokerState = { storage: new FakeStorage() };
  let hub;
  const hubNamespace = namespace(() => ({ fetch: (...args) => hub.fetch(typeof args[0] === "string" ? new Request(args[0]) : args[0]) }));
  const broker = new PairingBroker(brokerState, { RELAY_HUB: hubNamespace });
  const brokerNamespace = namespace(() => ({ fetch: (...args) => broker.fetch(...args) }));
  hub = new RelayHub(hubState, {
    RELAY_CONNECTOR_TOKEN: "connector-secret-for-test",
    PAIRING_BROKER: brokerNamespace,
  });

  const connector = new FakeSocket();
  connector.serializeAttachment({
    role: "pending",
    gatewayId: "gw_e2e_12345678",
    ip: "127.0.0.1",
    messageWindowAt: Date.now(),
    messageCount: 0,
  });
  connector.onPairingRequest = (frame) => hub.webSocketMessage(connector, JSON.stringify({
    type: "pairing.result",
    requestId: frame.requestId,
    ok: true,
    accessToken: "issued-device-token-".padEnd(64, "x"),
    inviteUri: "termai://pair?data=rotated-one-time-invite",
  }));
  hubState.sockets.push(connector);

  const rateCalls = [];
  const env = {
    IP_RATE_LIMITER: namespace(() => ({
      fetch: async (request) => {
        rateCalls.push(request.headers.get("X-TermAI-Client-IP"));
        return new Response(null, { status: 204 });
      },
    })),
    PAIRING_BROKER: brokerNamespace,
    RELAY_HUB: hubNamespace,
  };
  return { hub, connector, broker, workerEnv: env, rateCalls, brokerState };
}

test("public pairing route completes Worker -> Broker -> WSS connector -> Gateway result", async () => {
  const { hub, connector, workerEnv, rateCalls, brokerState } = setup();
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "connector.auth",
    token: "connector-secret-for-test",
    gatewayId: "gw_e2e_12345678",
    capabilities: ["pair-code"],
  }));

  const response = await worker.fetch(new Request("https://relay.example/v1/pair", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "CF-Connecting-IP": "203.0.113.70",
    },
    body: JSON.stringify({ code: "123456" }),
  }), workerEnv);

  assert.equal(response.status, 200);
  assert.equal(response.headers.get("cache-control"), "no-store");
  assert.equal(response.headers.get("pragma"), "no-cache");
  const payload = await response.json();
  assert.equal(payload.accessToken, "issued-device-token-".padEnd(64, "x"));
  assert.equal(payload.inviteUri, "termai://pair?data=rotated-one-time-invite");
  assert.equal(rateCalls.length, 1);
  assert.equal(rateCalls[0], "203.0.113.70");
  assert.equal(JSON.parse(connector.sent[0]).type, "connector.ready");
  assert.equal(JSON.parse(connector.sent.at(-1)).type, "pairing.request");
  assert.equal((await brokerState.storage.get("active_gateways")).length, 1);
});

test("public pairing route rejects malformed codes before the broker or Gateway sees them", async () => {
  const { hub, connector, workerEnv, brokerState } = setup();
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "connector.auth",
    token: "connector-secret-for-test",
    gatewayId: "gw_e2e_12345678",
    capabilities: ["pair-code"],
  }));
  const response = await worker.fetch(new Request("https://relay.example/v1/pair", {
    method: "POST",
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": "203.0.113.71" },
    body: JSON.stringify({ code: "12x456" }),
  }), workerEnv);
  assert.equal(response.status, 400);
  assert.equal((await response.json()).error, "invalid_pairing_code");
  assert.equal(connector.sent.length, 1, "only connector.ready is sent; no pairing request is forwarded");
  assert.equal(await brokerState.storage.get("pair_attempt_budget"), undefined);
});

test("public WSS endpoint rejects requests without a WebSocket upgrade", async () => {
  const { workerEnv } = setup();
  const plain = await worker.fetch(new Request("https://relay.example/v1/connect"), workerEnv);
  assert.equal(plain.status, 426);
  assert.equal((await plain.json()).error, "websocket_required");

});


test("relay client can reconnect only with a freshly issued one-time grant", async () => {
  const { hub, connector, workerEnv } = setup();
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "connector.auth",
    token: "connector-secret-for-test",
    gatewayId: "gw_e2e_12345678",
    capabilities: ["pair-code"],
  }));

  const firstGrant = "first-one-time-grant-".padEnd(43, "a");
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "grant.register",
    grant: firstGrant,
    expiresAt: Date.now() + 60_000,
  }));
  const firstClient = new FakeSocket();
  firstClient.serializeAttachment({ role: "pending", ip: "203.0.113.80", messageWindowAt: Date.now(), messageCount: 0 });
  hub.state.sockets.push(firstClient);
  await hub.webSocketMessage(firstClient, JSON.stringify({ type: "client.auth", grant: firstGrant }));
  assert.equal(firstClient.attachment.role, "client");
  assert.equal(firstClient.closed, null);

  firstClient.close(1006, "network_lost");
  await hub.webSocketClose(firstClient, 1006, "network_lost");

  const secondGrant = "second-one-time-grant".padEnd(43, "b");
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "grant.register",
    grant: secondGrant,
    expiresAt: Date.now() + 60_000,
  }));
  const secondClient = new FakeSocket();
  secondClient.serializeAttachment({ role: "pending", ip: "203.0.113.81", messageWindowAt: Date.now(), messageCount: 0 });
  hub.state.sockets.push(secondClient);
  await hub.webSocketMessage(secondClient, JSON.stringify({ type: "client.auth", grant: secondGrant }));

  assert.equal(secondClient.attachment.role, "client");
  assert.equal(secondClient.closed, null);
  assert.match(secondClient.sent.at(-1), /client.ready/);
  assert.equal(connector.sent.filter((frame) => frame.includes("client.connected")).length, 2);
  assert.equal(connector.sent.filter((frame) => frame.includes("client.disconnected")).length, 1);
});
