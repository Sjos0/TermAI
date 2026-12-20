import test from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";

const configuredBase = process.env.TERMAI_RELAY_PUBLIC_URL ??
  "https://termai-relay.fariassamuel0000.workers.dev";

test("deployed public relay completes a real TLS WebSocket upgrade on /v1/connect", {
  timeout: 20_000,
}, async () => {
  assert.equal(typeof WebSocket, "function", "Node 22 WebSocket global is required");
  const endpoint = new URL("/v1/connect", configuredBase);
  endpoint.protocol = "wss:";
  endpoint.searchParams.set("gateway_id", "ci_" + randomUUID().replaceAll("-", ""));

  const socket = new WebSocket(endpoint);
  const outcome = await new Promise((resolve, reject) => {
    let opened = false;
    const timeout = setTimeout(() => {
      socket.close();
      reject(new Error("Timed out waiting for the public WSS handshake/close"));
    }, 15_000);

    socket.addEventListener("open", () => {
      opened = true;
      // No live Gateway is expected for this isolated smoke probe. The Worker
      // must first complete the real TLS/WSS upgrade, then reject this
      // unauthenticated client with the documented gateway_offline close.
      socket.send(JSON.stringify({ type: "client.auth", grant: "g".repeat(43) }));
    }, { once: true });

    socket.addEventListener("close", (event) => {
      clearTimeout(timeout);
      resolve({ opened, code: event.code, reason: event.reason });
    }, { once: true });

    socket.addEventListener("error", () => {
      clearTimeout(timeout);
      reject(new Error("Public WSS connection failed before a close frame"));
    }, { once: true });
  });

  assert.equal(outcome.opened, true, "the public TLS/WebSocket handshake must succeed");
  assert.equal(outcome.code, 1013, "the Worker must reach RelayHub and report the absent Gateway");
  assert.equal(outcome.reason, "gateway_offline");
});
