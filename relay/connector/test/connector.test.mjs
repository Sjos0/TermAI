import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createClientHandshake, createServerHandshake, handshakeFrame, loadOrCreateGatewayIdentity, parseHandshakeFrame } from "../src/crypto.mjs";
import { connectorLimits, RelayConnector, validateGatewayPath } from "../src/connector.mjs";
import { writeInvite } from "../src/invite.mjs";

test("gateway identity is persistent and private", () => {
  const dir = mkdtempSync(join(tmpdir(), "termai-relay-identity-"));
  try {
    const first = loadOrCreateGatewayIdentity(dir);
    const second = loadOrCreateGatewayIdentity(dir);
    assert.equal(first.fingerprint, second.fingerprint);
    assert.equal(statSync(join(dir, "gateway-identity-ed25519.pem")).mode & 0o777, 0o600);
    assert.match(readFileSync(join(dir, "gateway-identity-ed25519.pem"), "utf8"), /BEGIN PRIVATE KEY/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("X25519 handshake authenticates the gateway and encrypts in both directions", () => {
  const dir = mkdtempSync(join(tmpdir(), "termai-relay-crypto-"));
  try {
    const identity = loadOrCreateGatewayIdentity(dir);
    const client = createClientHandshake({ gatewayId: "gw_test_12345678" });
    const server = createServerHandshake({ gatewayId: "gw_test_12345678", clientHello: client.hello, identityPrivateKeyPem: identity.privateKeyPem });
    const clientSession = client.complete(server.hello, identity.publicKeyRaw);
    assert.equal(server.session.decrypt(clientSession.encrypt(Buffer.from("client"))).toString(), "client");
    const serverFrame = server.session.encrypt(Buffer.from("server"));
    assert.equal(clientSession.decrypt(serverFrame).toString(), "server");
    assert.throws(() => clientSession.decrypt(serverFrame), /replay_or_out_of_order_frame/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("handshake frame parser rejects oversized and non-handshake frames", () => {
  assert.deepEqual(parseHandshakeFrame(handshakeFrame({ type: "client_hello", version: 1 })), { type: "client_hello", version: 1 });
  assert.throws(() => parseHandshakeFrame(Buffer.alloc(9000, 1)), /invalid_handshake_frame/);
});

test("gateway paths reject traversal, encoded separators, and external URLs", () => {
  assert.equal(validateGatewayPath("/api/v1/health"), "/api/v1/health");
  for (const path of ["//evil.test/x", "/a/../b", "/a/%2e%2e/b", "/a%2fb", "https://evil.test", "/x\\y"]) {
    assert.throws(() => validateGatewayPath(path), /gateway_path_rejected/);
  }
});

test("gateway requests are restricted to loopback:8765 and safe methods", async () => {
  const connector = new RelayConnector({ relayUrl: "wss://relay.example/v1/connect", gatewayId: "gw_test_12345678", connectorToken: "x", gatewayBaseUrl: "http://127.0.0.1:8765" }, {
    WebSocketImpl: class {}, fetchImpl: async () => new Response("{}", { status: 200 }),
  });
  await assert.rejects(() => connector.gatewayRequest("DELETE", "/api/v1/health"), /gateway_method_rejected/);
  connector.config.gatewayBaseUrl = "http://0.0.0.0:8765";
  await assert.rejects(() => connector.gatewayRequest("GET", "/api/v1/health"), /gateway_must_be_loopback_8765/);
});

test("SSE stream is parsed incrementally into encrypted relay events", async () => {
  const sent = [];
  const connector = new RelayConnector({ relayUrl: "wss://relay.example", gatewayId: "gw_test_12345678", connectorToken: "x", gatewayBaseUrl: "http://127.0.0.1:8765" }, {
    WebSocketImpl: class {},
    fetchImpl: async () => new Response('event: token\ndata: {"text":"hello"}\n\nevent: done\ndata: {}\n\n', { status: 200, headers: { "content-type": "text/event-stream" } }),
  });
  connector.socket = { readyState: 1, bufferedAmount: 0, send: (value) => sent.push(JSON.parse(Buffer.from(value).toString("utf8"))), close() {} };
  connector.session = { encrypt: (value) => Buffer.from(value) };
  await connector.streamGateway({ id: "req-1", path: "/api/v1/sessions/s1/messages", token: "device-token", body: { content: "hi" } });
  assert.deepEqual(sent.map((item) => item.type), ["stream.event", "stream.event", "stream.done"]);
  assert.equal(sent[0].data, '{"text":"hello"}');
});

test("invite CLI awaits the asynchronous invite before writing its URI", async () => {
  const output = [];
  const connector = {
    issueInvite: async () => {
      await Promise.resolve();
      return "termai://pair?data=valid";
    },
  };
  const invite = await writeInvite(connector, (value) => output.push(value));
  assert.equal(invite, "termai://pair?data=valid");
  assert.deepEqual(output, ["termai://pair?data=valid\n"]);
});

test("invite CLI does not print an invalid or rejected invite", async () => {
  const output = [];
  await assert.rejects(
    () => writeInvite({ issueInvite: async () => { throw new Error("grant_registration_failed"); } }, (value) => output.push(value)),
    /grant_registration_failed/,
  );
  assert.deepEqual(output, []);
  await assert.rejects(
    () => writeInvite({ issueInvite: async () => "[object Promise]" }, (value) => output.push(value)),
    /invalid_invite_result/,
  );
  assert.deepEqual(output, []);
});

test("encrypted relay frame limit accepts the exact maximum and rejects one byte over", () => {
  const connector = new RelayConnector({ relayUrl: "wss://relay.example", gatewayId: "gw_test_12345678", connectorToken: "x", gatewayBaseUrl: "http://127.0.0.1:8765" }, {
    WebSocketImpl: class {},
  });
  const socket = { readyState: 1, bufferedAmount: 0, closed: null, send() {}, close(code, reason) { this.closed = { code, reason }; } };
  connector.socket = socket;
  let frameSize = connectorLimits.maxRelayFrameBytes;
  connector.session = { encrypt: () => Buffer.alloc(frameSize) };
  assert.equal(connector.sendEncrypted({ type: "boundary" }), true);
  frameSize += 1;
  assert.equal(connector.sendEncrypted({ type: "oversized" }), false);
  assert.equal(socket.closed.code, 1009);
});


test("connector enforces the inbound encrypted-frame limit at the exact boundary", async () => {
  const connector = new RelayConnector({ relayUrl: "wss://relay.example", gatewayId: "gw_test_12345678", connectorToken: "x", gatewayBaseUrl: "http://127.0.0.1:8765" }, {
    WebSocketImpl: class {},
  });
  let handled = 0;
  connector.session = { decrypt: () => Buffer.from(JSON.stringify({ type: "cancel", id: "r1" })) };
  connector.handleApplicationMessage = async () => { handled += 1; };
  const maximum = Buffer.alloc(connectorLimits.maxRelayFrameBytes);
  maximum[0] = 0x02;
  await connector.handleMessage(maximum);
  assert.equal(handled, 1);

  const oversized = Buffer.alloc(connectorLimits.maxRelayFrameBytes + 1);
  oversized[0] = 0x02;
  await assert.rejects(() => connector.handleMessage(oversized), /relay_frame_too_large/);
  assert.equal(handled, 1);
});


test("streamGateway rejects malformed tokens and oversized bodies before loopback fetch", async () => {
  let fetchCalls = 0;
  const sent = [];
  const connector = new RelayConnector({ relayUrl: "wss://relay.example", gatewayId: "gw_test_12345678", connectorToken: "x", gatewayBaseUrl: "http://127.0.0.1:8765" }, {
    WebSocketImpl: class {},
    fetchImpl: async () => { fetchCalls += 1; return new Response("ok"); },
  });
  connector.socket = { readyState: 1, bufferedAmount: 0, send: (value) => sent.push(JSON.parse(Buffer.from(value).toString("utf8"))), close() {} };
  connector.session = { encrypt: (value) => value };

  await connector.streamGateway({ id: "bad-token", path: "/api/v1/sessions/s1/messages", token: 42, body: {} });
  await connector.streamGateway({ id: "large-body", path: "/api/v1/sessions/s1/messages", token: "device-token", body: { content: "x".repeat(64 * 1024) } });
  assert.equal(fetchCalls, 0);
  assert.deepEqual(sent.map((message) => message.type), ["stream.error", "stream.error"]);
});


test("gatewayRequest measures POST body limits in UTF-8 bytes", async () => {
  let fetchCalls = 0;
  const connector = new RelayConnector({ relayUrl: "wss://relay.example", gatewayId: "gw_test_12345678", connectorToken: "x", gatewayBaseUrl: "http://127.0.0.1:8765" }, {
    WebSocketImpl: class {},
    fetchImpl: async () => { fetchCalls += 1; return new Response("ok"); },
  });
  await assert.rejects(
    () => connector.gatewayRequest("POST", "/api/v1/pair", { content: "é".repeat(33 * 1024) }),
    /gateway_request_too_large/,
  );
  assert.equal(fetchCalls, 0);
});


test("six-digit relay pairing exchanges the Gateway code and returns a relay invite", async () => {
  const dir = mkdtempSync(join(tmpdir(), "termai-relay-pair-code-"));
  try {
    const identity = loadOrCreateGatewayIdentity(dir);
    const sent = [];
    const connector = new RelayConnector({
      relayUrl: "wss://relay.example/v1/connect",
      gatewayId: "gw_test_12345678",
      connectorToken: "x",
      gatewayBaseUrl: "http://127.0.0.1:8765",
    }, {
      WebSocketImpl: class {},
      fetchImpl: async (url, options) => {
        assert.equal(new URL(url).pathname, "/api/v1/pair");
        assert.equal(options.method, "POST");
        assert.equal(JSON.parse(options.body).code, "123456");
        return new Response(JSON.stringify({ accessToken: "a".repeat(64) }), {
          status: 200,
          headers: { "content-type": "application/json" },
        });
      },
    });
    connector.identity = identity;
    connector.socket = { readyState: 1, send: (value) => sent.push(JSON.parse(value)) };
    connector.createGrant = async () => ({ grant: "g".repeat(43), expiresAt: Date.now() + 300_000 });
    await connector.handlePairingRequest({
      requestId: "12345678-1234-1234-1234-123456789abc",
      code: "123456",
    });
    const result = sent.find((message) => message.type === "pairing.result");
    assert.equal(result.ok, true);
    assert.equal(result.accessToken, "a".repeat(64));
    assert.match(result.inviteUri, /^termai:\/\/pair\?data=/);
    assert.equal(result.requestId, "12345678-1234-1234-1234-123456789abc");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("invalid Gateway code revokes its unused relay grant and returns a sanitized error", async () => {
  const dir = mkdtempSync(join(tmpdir(), "termai-relay-pair-invalid-"));
  try {
    const identity = loadOrCreateGatewayIdentity(dir);
    const sent = [];
    const revoked = [];
    const connector = new RelayConnector({
      relayUrl: "wss://relay.example/v1/connect",
      gatewayId: "gw_test_12345678",
      connectorToken: "x",
      gatewayBaseUrl: "http://127.0.0.1:8765",
    }, {
      WebSocketImpl: class {},
      fetchImpl: async () => new Response(JSON.stringify({ error: "invalid_pairing_code" }), {
        status: 401,
        headers: { "content-type": "application/json" },
      }),
    });
    connector.identity = identity;
    connector.socket = { readyState: 1, send: (value) => sent.push(JSON.parse(value)) };
    connector.createGrant = async () => ({ grant: "g".repeat(43), expiresAt: Date.now() + 300_000 });
    connector.revokeGrant = async (grant) => revoked.push(grant);
    await connector.handlePairingRequest({
      requestId: "12345678-1234-1234-1234-123456789abc",
      code: "000000",
    });
    const result = sent.find((message) => message.type === "pairing.result");
    assert.equal(result.ok, false);
    assert.equal(result.status, 401);
    assert.equal(result.error, "invalid_pairing_code");
    assert.deepEqual(revoked, ["g".repeat(43)]);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("pairing request rejects malformed codes before creating a grant or calling Gateway", async () => {
  let grants = 0;
  let fetchCalls = 0;
  const sent = [];
  const connector = new RelayConnector({
    relayUrl: "wss://relay.example/v1/connect",
    gatewayId: "gw_test_12345678",
    connectorToken: "x",
    gatewayBaseUrl: "http://127.0.0.1:8765",
  }, {
    WebSocketImpl: class {},
    fetchImpl: async () => { fetchCalls += 1; return new Response("{}"); },
  });
  connector.socket = { readyState: 1, send: (value) => sent.push(JSON.parse(value)) };
  connector.createGrant = async () => { grants += 1; return { grant: "g".repeat(43), expiresAt: Date.now() + 300_000 }; };
  await connector.handlePairingRequest({
    requestId: "12345678-1234-1234-1234-123456789abc",
    code: "12x456",
  });
  assert.equal(grants, 0);
  assert.equal(fetchCalls, 0);
  assert.equal(sent[0].error, "invalid_pairing_request");
});
