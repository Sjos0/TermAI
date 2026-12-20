import { randomBytes, randomUUID } from "node:crypto";
import { createServerHandshake, handshakeFrame, parseHandshakeFrame } from "./crypto.mjs";

const GRANT_TTL_MS = 5 * 60 * 1000;
const MAX_RESPONSE_BYTES = 2 * 1024 * 1024;
const MAX_RELAY_FRAME_BYTES = MAX_RESPONSE_BYTES + 64 * 1024;
const ALLOWED_METHODS = new Set(["GET", "POST"]);

export function validateGatewayPath(rawPath) {
  if (typeof rawPath !== "string" || !rawPath.startsWith("/") ||
      rawPath.startsWith("//") || rawPath.length > 2048 ||
      /[\\\r\n]/.test(rawPath) || /%2f|%5c|%2e/i.test(rawPath) ||
      rawPath.split("?")[0].split("/").some((part) => part === "." || part === "..")) {
    throw new Error("gateway_path_rejected");
  }
  return rawPath;
}

function decodeText(data) {
  if (typeof data === "string") return data;
  if (data instanceof ArrayBuffer) return Buffer.from(data).toString("utf8");
  if (ArrayBuffer.isView(data)) return Buffer.from(data.buffer, data.byteOffset, data.byteLength).toString("utf8");
  return "";
}

function toBuffer(data) {
  if (Buffer.isBuffer(data)) return data;
  if (data instanceof ArrayBuffer) return Buffer.from(data);
  if (ArrayBuffer.isView(data)) return Buffer.from(data.buffer, data.byteOffset, data.byteLength);
  return Buffer.from(data);
}

export class RelayConnector {
  constructor(config, dependencies = {}) {
    this.config = config;
    this.WebSocketImpl = dependencies.WebSocketImpl ?? globalThis.WebSocket;
    this.fetchImpl = dependencies.fetchImpl ?? globalThis.fetch;
    this.logger = dependencies.logger ?? { info() {}, warn() {}, error() {} };
    this.onReady = dependencies.onReady ?? (() => {});
    this.socket = null;
    this.session = null;
    this.pending = new Map();
    this.controllers = new Map();
    this.stopped = false;
    this.identity = config.identity;
    if (typeof this.WebSocketImpl !== "function") throw new Error("websocket_runtime_unavailable");
  }

  stop() {
    this.stopped = true;
    try { this.socket?.close(1000, "connector_stopping"); } catch {}
    this.finishCurrent?.();
  }

  relayUrl() {
    const url = new URL(this.config.relayUrl);
    if (url.protocol !== "wss:" && !(url.protocol === "ws:" && this.config.allowInsecureLocalRelay === true)) {
      throw new Error("relay_requires_wss");
    }
    if (url.username || url.password || url.hash) throw new Error("invalid_relay_url");
    url.pathname = "/v1/connect";
    url.search = "";
    url.searchParams.set("gateway_id", this.config.gatewayId);
    return url.toString();
  }

  async connectOnce() {
    if (this.stopped) return;
    return new Promise((resolve, reject) => {
      let settled = false;
      const finish = (error) => {
        if (settled) return;
        settled = true;
        this.socket = null;
        this.session = null;
        for (const item of this.pending.values()) {
          clearTimeout(item.timer);
          item.reject(new Error("relay_disconnected"));
        }
        this.pending.clear();
        for (const controller of this.controllers.values()) controller.abort();
        this.controllers.clear();
        if (error) reject(error);
        else resolve();
      };

      const socket = new this.WebSocketImpl(this.relayUrl());
      this.socket = socket;
      socket.binaryType = "arraybuffer";
      socket.addEventListener("open", () => {
        socket.send(JSON.stringify({
          type: "connector.auth",
          token: this.config.connectorToken,
          gatewayId: this.config.gatewayId,
          capabilities: ["pair-code"],
        }));
      }, { once: true });
      socket.addEventListener("message", (event) => {
        void this.handleMessage(event.data).catch((error) => {
          this.logger.warn("relay message rejected: " + error.message);
          try { socket.close(1008, "invalid_relay_message"); } catch {}
        });
      });
      socket.addEventListener("close", () => finish());
      socket.addEventListener("error", () => finish(new Error("relay_connection_failed")));
      this.finishCurrent = finish;
    });
  }

  async handleMessage(data) {
    if (typeof data === "string") {
      if (Buffer.byteLength(data, "utf8") > 2048) throw new Error("relay_control_frame_too_large");
      const control = JSON.parse(data);
      if (control.type === "connector.ready") {
        this.logger.info("relay connector authenticated");
        this.onReady();
        return;
      }
      if (control.type === "grant.registered" || control.type === "grant.revoked") {
        const pending = this.pending.get(control.requestId);
        if (pending) {
          clearTimeout(pending.timer);
          this.pending.delete(control.requestId);
          pending.resolve();
        }
        return;
      }
      if (control.type === "grant.rejected") throw new Error("relay_grant_rejected");
      if (control.type === "pairing.request") {
        await this.handlePairingRequest(control);
        return;
      }
      if (control.type === "client.connected") {
        this.session = null;
        return;
      }
      if (control.type === "client.disconnected") {
        this.session = null;
        for (const controller of this.controllers.values()) controller.abort();
        this.controllers.clear();
        return;
      }
      return;
    }

    const frame = toBuffer(data);
    if (frame.byteLength === 0 || frame.byteLength > MAX_RELAY_FRAME_BYTES) {
      throw new Error("relay_frame_too_large");
    }
    if (frame[0] === 0x01) {
      await this.handleClientHello(parseHandshakeFrame(frame));
      return;
    }
    if (frame[0] === 0x02) {
      if (!this.session) throw new Error("encrypted_frame_before_handshake");
      const payload = JSON.parse(this.session.decrypt(frame).toString("utf8"));
      await this.handleApplicationMessage(payload);
      return;
    }
    throw new Error("unknown_relay_frame");
  }

  async registerGrant(grant, expiresAt) {
    if (!this.socket || this.socket.readyState !== 1) throw new Error("relay_not_connected");
    const requestId = randomUUID();
    await new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(requestId);
        reject(new Error("grant_registration_timeout"));
      }, 5000);
      this.pending.set(requestId, { resolve, reject, timer });
      this.socket.send(JSON.stringify({ type: "grant.register", requestId, grant, expiresAt }));
    });
  }

  async createGrant() {
    const grant = randomBytes(32).toString("base64url");
    const expiresAt = Date.now() + GRANT_TTL_MS;
    await this.registerGrant(grant, expiresAt);
    return { grant, expiresAt };
  }

  async revokeGrant(grant) {
    if (!this.socket || this.socket.readyState !== 1) return;
    const requestId = randomUUID();
    await new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(requestId);
        reject(new Error("grant_revocation_timeout"));
      }, 5000);
      this.pending.set(requestId, { resolve, reject, timer });
      this.socket.send(JSON.stringify({ type: "grant.revoke", requestId, grant }));
    });
  }

  inviteUriForGrant(grant, expiresAt) {
    const payload = {
      version: 1,
      relayUrl: this.config.relayUrl,
      gatewayId: this.config.gatewayId,
      gatewayKey: this.identity.publicKeyRaw.toString("base64url"),
      fingerprint: this.identity.fingerprint,
      grant,
      expiresAt,
    };
    return "termai://pair?data=" + Buffer.from(JSON.stringify(payload)).toString("base64url");
  }

  async issueInvite() {
    const { grant, expiresAt } = await this.createGrant();
    return this.inviteUriForGrant(grant, expiresAt);
  }

  async handlePairingRequest(control) {
    const requestId = control?.requestId;
    const code = control?.code;
    const sendResult = (result) => {
      if (!this.socket || this.socket.readyState !== 1) return;
      this.socket.send(JSON.stringify({ type: "pairing.result", requestId, ...result }));
    };
    if (typeof requestId !== "string" || !/^[0-9a-f-]{36}$/i.test(requestId) ||
        typeof code !== "string" || !/^[0-9]{6}$/.test(code)) {
      sendResult({ ok: false, status: 400, error: "invalid_pairing_request" });
      return;
    }

    let grant;
    let expiresAt;
    try {
      const issued = await this.createGrant();
      grant = issued.grant;
      expiresAt = issued.expiresAt;
      const response = await this.gatewayRequest("POST", "/api/v1/pair", { code });
      if (response.status < 200 || response.status >= 300) {
        await this.revokeGrant(grant).catch(() => {});
        let error = "invalid_pairing_code";
        try {
          const payload = JSON.parse(response.body);
          if (typeof payload.error === "string" && /^[a-z0-9_]{1,64}$/.test(payload.error)) error = payload.error;
        } catch {}
        sendResult({ ok: false, status: response.status, error });
        return;
      }

      let payload;
      try { payload = JSON.parse(response.body); } catch { payload = null; }
      if (!payload || typeof payload.accessToken !== "string" ||
          payload.accessToken.length < 32 || payload.accessToken.length > 4096) {
        await this.revokeGrant(grant).catch(() => {});
        sendResult({ ok: false, status: 502, error: "invalid_gateway_pairing_response" });
        return;
      }
      sendResult({
        ok: true,
        accessToken: payload.accessToken,
        inviteUri: this.inviteUriForGrant(grant, expiresAt),
      });
    } catch {
      if (grant) await this.revokeGrant(grant).catch(() => {});
      sendResult({ ok: false, status: 502, error: "gateway_pairing_unavailable" });
    }
  }

  async handleClientHello(clientHello) {
    if (this.session) throw new Error("client_already_connected");
    const result = createServerHandshake({
      gatewayId: this.config.gatewayId,
      clientHello,
      identityPrivateKeyPem: this.identity.privateKeyPem,
    });
    this.session = result.session;
    this.socket.send(handshakeFrame(result.hello));

    const nextGrant = await this.createGrant();
    this.sendEncrypted({
      type: "relay.grant",
      grant: nextGrant.grant,
      expiresAt: nextGrant.expiresAt,
    });
  }

  sendEncrypted(payload) {
    if (!this.session || !this.socket || this.socket.readyState !== 1) return false;
    const frame = this.session.encrypt(Buffer.from(JSON.stringify(payload), "utf8"));
    if (frame.byteLength > MAX_RELAY_FRAME_BYTES) {
      this.socket.close(1009, "relay_frame_too_large");
      return false;
    }
    if (this.socket.bufferedAmount > 1024 * 1024) {
      this.socket.close(1013, "client_backpressure");
      return false;
    }
    this.socket.send(frame);
    return true;
  }

  async handleApplicationMessage(message) {
    if (!message || typeof message !== "object" || typeof message.type !== "string") {
      throw new Error("invalid_application_message");
    }

    if (message.type === "pair") {
      if (typeof message.code !== "string" || !/^[0-9]{6}$/.test(message.code)) {
        this.sendEncrypted({ type: "pair.result", id: message.id, ok: false, error: "invalid_pairing_code" });
        return;
      }
      const response = await this.gatewayRequest("POST", "/api/v1/pair", { code: message.code });
      if (response.status >= 200 && response.status < 300) {
        const relayGrant = await this.createGrant();
        this.sendEncrypted({
          type: "pair.result",
          id: message.id,
          ok: true,
          status: response.status,
          body: response.body,
          relayGrant,
        });
      } else {
        this.sendEncrypted({
          type: "pair.result",
          id: message.id,
          ok: false,
          status: response.status,
          body: response.body,
        });
      }
      return;
    }

    if (message.type === "http") {
      const response = await this.gatewayRequest(message.method, message.path, message.body, message.token);
      this.sendEncrypted({
        type: "http.response",
        id: message.id,
        status: response.status,
        contentType: response.contentType,
        body: response.body,
      });
      return;
    }

    if (message.type === "stream") {
      await this.streamGateway(message);
      return;
    }

    if (message.type === "cancel") {
      const controller = this.controllers.get(message.id);
      if (controller) controller.abort();
      return;
    }

    this.sendEncrypted({ type: "protocol.error", id: message.id, error: "unsupported_operation" });
  }

  gatewayUrl(path) {
    const safePath = validateGatewayPath(path);
    const base = new URL(this.config.gatewayBaseUrl);
    if (base.protocol !== "http:" || !["127.0.0.1", "::1", "[::1]"].includes(base.hostname) ||
        base.port !== "8765" || base.username || base.password) {
      throw new Error("gateway_must_be_loopback_8765");
    }
    const target = new URL(safePath, base);
    if (target.origin !== base.origin) throw new Error("gateway_origin_rejected");
    return target;
  }

  async gatewayRequest(method, path, body, token, signal) {
    const normalizedMethod = String(method ?? "GET").toUpperCase();
    if (!ALLOWED_METHODS.has(normalizedMethod)) throw new Error("gateway_method_rejected");
    const url = this.gatewayUrl(path);
    const headers = { Accept: "application/json, text/event-stream" };
    if (token !== undefined && token !== null && token !== "") {
      if (typeof token !== "string" || token.length > 4096) throw new Error("invalid_device_token");
      headers.Authorization = "Bearer " + token;
    }
    let requestBody;
    if (normalizedMethod === "POST") {
      headers["Content-Type"] = "application/json";
      requestBody = JSON.stringify(body ?? {});
      if (Buffer.byteLength(requestBody, "utf8") > 64 * 1024) throw new Error("gateway_request_too_large");
    }
    const response = await this.fetchImpl(url, {
      method: normalizedMethod,
      headers,
      body: requestBody,
      redirect: "error",
      signal: signal ?? AbortSignal.timeout(30_000),
    });
    const text = await response.text();
    if (Buffer.byteLength(text, "utf8") > MAX_RESPONSE_BYTES) throw new Error("gateway_response_too_large");
    return { status: response.status, contentType: response.headers.get("content-type") ?? "application/json", body: text };
  }

  async streamGateway(message) {
    const controller = new AbortController();
    this.controllers.set(message.id, controller);
    try {
      const method = String(message.method ?? "POST").toUpperCase();
      if (method !== "POST") throw new Error("stream_method_rejected");
      const url = this.gatewayUrl(message.path);
      const headers = {
        Accept: "text/event-stream, application/json",
        "Content-Type": "application/json",
      };
      if (message.token !== undefined && message.token !== null && message.token !== "") {
        if (typeof message.token !== "string" || message.token.length > 4096) {
          throw new Error("invalid_device_token");
        }
        headers.Authorization = "Bearer " + message.token;
      }
      const requestBody = JSON.stringify(message.body ?? {});
      if (Buffer.byteLength(requestBody, "utf8") > 64 * 1024) throw new Error("gateway_request_too_large");
      const response = await this.fetchImpl(url, {
        method: "POST",
        headers,
        body: requestBody,
        redirect: "error",
        signal: controller.signal,
      });
      if (!response.ok) {
        const body = (await response.text()).slice(0, 8192);
        this.sendEncrypted({ type: "stream.error", id: message.id, status: response.status, body });
        return;
      }
      if (!response.body) {
        this.sendEncrypted({ type: "stream.done", id: message.id });
        return;
      }
      const reader = response.body.getReader();
      const decoder = new TextDecoder();
      let buffer = "";
      let event = "message";
      let data = [];
      while (true) {
        const { value, done } = await reader.read();
        if (done) break;
        buffer += decoder.decode(value, { stream: true });
        if (Buffer.byteLength(buffer, "utf8") > MAX_RESPONSE_BYTES) throw new Error("gateway_stream_event_too_large");
        let boundary;
        while ((boundary = buffer.indexOf("\n")) >= 0) {
          const line = buffer.slice(0, boundary).replace(/\r$/, "");
          buffer = buffer.slice(boundary + 1);
          if (line === "") {
            if (data.length) {
              this.sendEncrypted({ type: "stream.event", id: message.id, event, data: data.join("\n") });
            }
            event = "message";
            data = [];
          } else if (line.startsWith("event:")) {
            event = line.slice(6).trim();
          } else if (line.startsWith("data:")) {
            data.push(line.slice(5).replace(/^ /, ""));
          }
        }
      }
      if (data.length) this.sendEncrypted({ type: "stream.event", id: message.id, event, data: data.join("\n") });
      this.sendEncrypted({ type: "stream.done", id: message.id });
    } catch (error) {
      if (error.name !== "AbortError") {
        this.sendEncrypted({ type: "stream.error", id: message.id, error: "gateway_stream_failed" });
      }
    } finally {
      this.controllers.delete(message.id);
    }
  }
}

export const connectorLimits = Object.freeze({ maxResponseBytes: MAX_RESPONSE_BYTES, maxRelayFrameBytes: MAX_RELAY_FRAME_BYTES });
