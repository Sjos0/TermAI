import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createClientHandshake, createServerHandshake, handshakeFrame, loadOrCreateGatewayIdentity, parseHandshakeFrame } from "../src/crypto.mjs";
import { RelayConnector, validateGatewayPath } from "../src/connector.mjs";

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
