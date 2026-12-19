const MAX_FRAME_BYTES = 2 * 1024 * 1024 + 64 * 1024;
const MAX_GRANT_TTL_MS = 5 * 60 * 1000;
const RATE_WINDOW_MS = 60 * 1000;
const IP_CONNECTION_LIMIT = 5;
const GATEWAY_CONNECTION_LIMIT = 30;
const MESSAGE_WINDOW_MS = 60 * 1000;
const MESSAGE_LIMIT = 1200;

function bytesOf(value) {
  if (typeof value === "string") return new TextEncoder().encode(value);
  if (value instanceof ArrayBuffer) return new Uint8Array(value);
  if (ArrayBuffer.isView(value)) return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
  return new Uint8Array();
}

function constantTimeEqual(left, right) {
  const a = new TextEncoder().encode(String(left ?? ""));
  const b = new TextEncoder().encode(String(right ?? ""));
  let difference = a.length ^ b.length;
  const length = Math.max(a.length, b.length);
  for (let index = 0; index < length; index += 1) {
    difference |= (a[index] ?? 0) ^ (b[index] ?? 0);
  }
  return difference === 0;
}

async function sha256Hex(value) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function parseControl(message) {
  if (typeof message !== "string" || message.length > 2048) return null;
  try {
    const value = JSON.parse(message);
    return value && typeof value === "object" && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
}

function closeSocket(socket, code = 1008, reason = "policy_violation") {
  try { socket.close(code, reason); } catch { /* socket already closed */ }
}

export class RelayHub {
  constructor(state, env) {
    this.state = state;
    this.env = env;
    this.rate = new Map();
  }

  async fetch(request) {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return Response.json({ error: "websocket_required" }, { status: 426 });
    }

    const ip = request.headers.get("CF-Connecting-IP") ?? "unknown";
    if (!this.allowConnection(ip)) {
      return Response.json({ error: "rate_limited" }, { status: 429 });
    }

    const pair = new WebSocketPair();
    const client = pair[0];
    const server = pair[1];
    this.state.acceptWebSocket(server);
    server.serializeAttachment({
      role: "pending",
      ip,
      messageWindowAt: Date.now(),
      messageCount: 0,
    });
    return new Response(null, { status: 101, webSocket: client });
  }

  allowConnection(ip, now = Date.now()) {
    const keys = ["ip:" + ip, "gateway"];
    for (const key of keys) {
      const entry = this.rate.get(key);
      const limit = key === "gateway" ? GATEWAY_CONNECTION_LIMIT : IP_CONNECTION_LIMIT;
      if (entry && now - entry.startedAt < RATE_WINDOW_MS && entry.count >= limit) return false;
    }
    for (const key of keys) {
      const entry = this.rate.get(key);
      if (!entry || now - entry.startedAt >= RATE_WINDOW_MS) {
        this.rate.set(key, { startedAt: now, count: 1 });
      } else {
        entry.count += 1;
      }
    }
    return true;
  }

  getSocket(role) {
    for (const socket of this.state.getWebSockets()) {
      const attachment = socket.deserializeAttachment() ?? {};
      if (attachment.role === role && socket.readyState === 1) return socket;
    }
    return null;
  }

  async webSocketMessage(socket, message) {
    const attachment = socket.deserializeAttachment() ?? {};
    const size = bytesOf(message).byteLength;
    if (size === 0 || size > MAX_FRAME_BYTES) {
      closeSocket(socket, 1009, "frame_too_large_or_empty");
      return;
    }

    if (!this.allowMessage(socket, attachment)) {
      closeSocket(socket, 1008, "message_rate_limited");
      return;
    }

    if (attachment.role === "pending") {
      const control = parseControl(message);
      if (!control) {
        closeSocket(socket, 1008, "authentication_required");
        return;
      }
      await this.authenticatePending(socket, control);
      return;
    }

    if (attachment.role === "connector" && typeof message === "string") {
      await this.handleConnectorControl(socket, parseControl(message));
      return;
    }

    if (typeof message === "string") {
      closeSocket(socket, 1008, "binary_frames_required");
      return;
    }

    const peerRole = attachment.role === "connector" ? "client" : "connector";
    const peer = this.getSocket(peerRole);
    if (!peer) {
      closeSocket(socket, 1013, "peer_unavailable");
      return;
    }

    try {
      peer.send(message);
    } catch {
      closeSocket(socket, 1011, "relay_forward_failed");
    }
  }

  allowMessage(socket, attachment) {
    const now = Date.now();
    const current = attachment.messageWindowAt ?? now;
    const count = now - current >= MESSAGE_WINDOW_MS ? 1 : (attachment.messageCount ?? 0) + 1;
    const startedAt = now - current >= MESSAGE_WINDOW_MS ? now : current;
    if (count > MESSAGE_LIMIT) return false;
    socket.serializeAttachment({ ...attachment, messageWindowAt: startedAt, messageCount: count });
    return true;
  }

  async authenticatePending(socket, control) {
    if (control.type === "connector.auth") {
      if (!this.env.RELAY_CONNECTOR_TOKEN ||
          !constantTimeEqual(control.token, this.env.RELAY_CONNECTOR_TOKEN)) {
        closeSocket(socket, 1008, "connector_auth_failed");
        return;
      }
      const previous = this.getSocket("connector");
      if (previous && previous !== socket) closeSocket(previous, 4001, "connector_replaced");
      const attachment = socket.deserializeAttachment() ?? {};
      socket.serializeAttachment({ ...attachment, role: "connector" });
      socket.send(JSON.stringify({ type: "connector.ready", protocolVersion: 1 }));
      return;
    }

    if (control.type !== "client.auth" || typeof control.grant !== "string" ||
        control.grant.length < 40 || control.grant.length > 128) {
      closeSocket(socket, 1008, "client_grant_required");
      return;
    }

    const connector = this.getSocket("connector");
    if (!connector) {
      closeSocket(socket, 1013, "gateway_offline");
      return;
    }

    if (this.getSocket("client")) {
      closeSocket(socket, 4002, "client_already_connected");
      return;
    }

    const digest = await sha256Hex(control.grant);
    const key = "grant:" + digest;
    const entry = await this.state.storage.get(key);
    if (!entry || entry.expiresAt <= Date.now()) {
      await this.state.storage.delete(key);
      closeSocket(socket, 1008, "grant_invalid_or_expired");
      return;
    }

    // Re-check after the async storage read: two grants may authenticate concurrently.
    // The first resumed continuation claims the single client slot synchronously.
    if (this.getSocket("client")) {
      closeSocket(socket, 4002, "client_already_connected");
      return;
    }

    // Claim the single-client slot before the next await so concurrent grants
    // cannot both pass the occupancy check.
    const attachment = socket.deserializeAttachment() ?? {};
    socket.serializeAttachment({ ...attachment, role: "client" });
    try {
      await this.state.storage.delete(key);
    } catch {
      closeSocket(socket, 1011, "grant_consumption_failed");
      return;
    }
    socket.send(JSON.stringify({ type: "client.ready", protocolVersion: 1 }));
    connector.send(JSON.stringify({ type: "client.connected" }));
  }

  async handleConnectorControl(socket, control) {
    if (!control || control.type !== "grant.register" ||
        typeof control.grant !== "string" ||
        control.grant.length < 40 || control.grant.length > 128 ||
        !Number.isSafeInteger(control.expiresAt)) {
      closeSocket(socket, 1008, "invalid_connector_control");
      return;
    }

    const now = Date.now();
    if (control.expiresAt <= now || control.expiresAt > now + MAX_GRANT_TTL_MS) {
      socket.send(JSON.stringify({ type: "grant.rejected" }));
      return;
    }

    const digest = await sha256Hex(control.grant);
    await this.state.storage.put("grant:" + digest, { expiresAt: control.expiresAt });
    socket.send(JSON.stringify({
      type: "grant.registered",
      requestId: typeof control.requestId === "string" ? control.requestId : "",
    }));
  }

  webSocketClose(socket, code, reason) {
    const role = socket.deserializeAttachment()?.role;
    if (role === "connector") {
      for (const peer of this.state.getWebSockets()) {
        if (peer !== socket && peer.deserializeAttachment()?.role === "client") {
          closeSocket(peer, 1013, "gateway_disconnected");
        }
      }
      return;
    }
    if (role === "client") {
      const connector = this.getSocket("connector");
      if (connector) connector.send(JSON.stringify({ type: "client.disconnected" }));
    }
  }

  webSocketError(socket) {
    closeSocket(socket, 1011, "websocket_error");
  }
}

export const relayLimits = Object.freeze({
  maxFrameBytes: MAX_FRAME_BYTES,
  grantTtlMs: MAX_GRANT_TTL_MS,
  ipConnectionLimit: IP_CONNECTION_LIMIT,
  gatewayConnectionLimit: GATEWAY_CONNECTION_LIMIT,
  messageLimit: MESSAGE_LIMIT,
});
