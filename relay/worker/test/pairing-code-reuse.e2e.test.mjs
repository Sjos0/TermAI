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
    if (frame?.type === "pairing.request") queueMicrotask(() => this.onPairingRequest?.(frame));
  }
  close(code, reason) {
    this.readyState = 3;
    this.closed = { code, reason };
  }
}

function namespace(resolve) {
  return { idFromName: (name) => name, get: (id) => resolve(id) };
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
  const hubNamespace = namespace(() => ({
    fetch: (...args) => hub.fetch(typeof args[0] === "string" ? new Request(args[0]) : args[0]),
  }));
  const broker = new PairingBroker(brokerState, { RELAY_HUB: hubNamespace });
  const brokerNamespace = namespace(() => ({ fetch: (...args) => broker.fetch(...args) }));
  hub = new RelayHub(hubState, {
    RELAY_CONNECTOR_TOKEN: "connector-secret-for-test",
    PAIRING_BROKER: brokerNamespace,
  });

  const connector = new FakeSocket();
  connector.serializeAttachment({
    role: "pending",
    gatewayId: "gw_reuse_12345678",
    ip: "127.0.0.1",
    messageWindowAt: Date.now(),
    messageCount: 0,
  });
  const consumedCodes = new Set();
  const forwardedCodes = [];
  connector.onPairingRequest = (frame) => {
    forwardedCodes.push(frame.code);
    const reused = consumedCodes.has(frame.code);
    consumedCodes.add(frame.code);
    hub.webSocketMessage(connector, JSON.stringify(reused ? {
      type: "pairing.result",
      requestId: frame.requestId,
      ok: false,
      status: 401,
      error: "invalid_or_expired_pairing_code",
    } : {
      type: "pairing.result",
      requestId: frame.requestId,
      ok: true,
      accessToken: "issued-device-token-".padEnd(64, "x"),
      inviteUri: "termai://pair?data=one-time-invite",
    }));
  };
  hubState.sockets.push(connector);

  const env = {
    IP_RATE_LIMITER: namespace(() => ({
      fetch: async () => new Response(null, { status: 204 }),
    })),
    PAIRING_BROKER: brokerNamespace,
    RELAY_HUB: hubNamespace,
  };
  return { hub, connector, env, forwardedCodes };
}

test("same six-digit pairing code is forwarded again and the Gateway one-time rejection is preserved end-to-end", async () => {
  const { hub, connector, env, forwardedCodes } = setup();
  await hub.webSocketMessage(connector, JSON.stringify({
    type: "connector.auth",
    token: "connector-secret-for-test",
    gatewayId: "gw_reuse_12345678",
    capabilities: ["pair-code"],
  }));

  async function pair(code) {
    return worker.fetch(new Request("https://relay.example/v1/pair", {
      method: "POST",
      headers: { "Content-Type": "application/json", "CF-Connecting-IP": "203.0.113.90" },
      body: JSON.stringify({ code }),
    }), env);
  }

  const first = await pair("482731");
  assert.equal(first.status, 200);
  assert.equal((await first.json()).accessToken, "issued-device-token-".padEnd(64, "x"));

  const reused = await pair("482731");
  assert.equal(reused.status, 401);
  assert.equal((await reused.json()).error, "invalid_or_expired_pairing_code");
  assert.deepEqual(forwardedCodes, ["482731", "482731"]);
  assert.equal(connector.sent.filter((frame) => frame.includes('"type":"pairing.request"')).length, 2);
});
