import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createClientHandshake, loadOrCreateGatewayIdentity, parseHandshakeFrame } from "../src/crypto.mjs";
import { RelayConnector } from "../src/connector.mjs";

test("local E2E: paired Android client exchanges encrypted frames with loopback Gateway", async () => {
  const dir = mkdtempSync(join(tmpdir(), "termai-relay-e2e-"));
  try {
    const identity = loadOrCreateGatewayIdentity(dir);
    const sent = [];
    const connector = new RelayConnector({
      gatewayId: "gw_local_e2e_12345678",
      gatewayBaseUrl: "http://127.0.0.1:8765",
      relayUrl: "wss://relay.example.test/v1/connect",
      connectorToken: "not-used-in-this-unit-test",
      identity,
    }, {
      WebSocketImpl: class {},
      fetchImpl: async (url, options) => {
        assert.equal(new URL(url).origin, "http://127.0.0.1:8765");
        assert.equal(options.method, "POST");
        assert.equal(new URL(url).pathname, "/api/v1/pair");
        assert.deepEqual(JSON.parse(options.body), { code: "123456" });
        return new Response(JSON.stringify({ accessToken: "device-token-from-local-gateway" }), {
          status: 200,
          headers: { "content-type": "application/json" },
        });
      },
    });
    connector.socket = {
      readyState: 1,
      bufferedAmount: 0,
      send: (frame) => sent.push(Buffer.from(frame)),
      close() {},
    };
    connector.createGrant = async () => ({ grant: "G".repeat(43), expiresAt: Date.now() + 300_000 });
    connector.registerGrant = async () => {};

    const client = createClientHandshake({ gatewayId: connector.config.gatewayId });
    await connector.handleClientHello(client.hello);
    const secondClient = createClientHandshake({ gatewayId: connector.config.gatewayId });
    await assert.rejects(() => connector.handleClientHello(secondClient.hello), /client_already_connected/);
    assert.equal(sent.length, 2, "server hello and encrypted next-grant frame are sent");

    const clientSession = client.complete(parseHandshakeFrame(sent[0]), identity.publicKeyRaw);
    const nextGrant = JSON.parse(clientSession.decrypt(sent[1]).toString("utf8"));
    assert.equal(nextGrant.type, "relay.grant");

    const request = { type: "pair", id: "pair-1", code: "123456" };
    await connector.handleMessage(clientSession.encrypt(Buffer.from(JSON.stringify(request))));
    assert.equal(sent.length, 3, "pair response is encrypted");
    const response = JSON.parse(clientSession.decrypt(sent[2]).toString("utf8"));
    assert.equal(response.type, "pair.result");
    assert.equal(response.id, "pair-1");
    assert.equal(response.ok, true);
    assert.equal(JSON.parse(response.body).accessToken, "device-token-from-local-gateway");
    assert.equal(response.relayGrant.grant, "G".repeat(43));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
