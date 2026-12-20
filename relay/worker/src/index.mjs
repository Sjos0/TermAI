import { RelayHub } from "./relay-hub.mjs";
import { PairingBroker } from "./pairing-broker.mjs";
import { IpRateLimiter, ipRateLimits } from "./ip-rate-limiter.mjs";

const GATEWAY_ID_PATTERN = /^[a-zA-Z0-9_-]{8,80}$/;
const MAX_PAIR_BODY_BYTES = 1024;

async function readBodyWithLimit(request, maxBytes) {
  if (!request.body) return { tooLarge: false, text: "" };

  const reader = request.body.getReader();
  const chunks = [];
  let totalBytes = 0;

  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;

      totalBytes += value.byteLength;
      if (totalBytes > maxBytes) {
        await reader.cancel();
        return { tooLarge: true };
      }
      chunks.push(value);
    }
  } catch (error) {
    await reader.cancel().catch(() => {});
    throw error;
  } finally {
    reader.releaseLock();
  }

  const bytes = new Uint8Array(totalBytes);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return { tooLarge: false, text: new TextDecoder().decode(bytes) };
}

async function checkClientRateLimit(request, env) {
  const ip = request.headers.get("CF-Connecting-IP") || "unknown";
  const limiterId = env.IP_RATE_LIMITER.idFromName("global");
  return env.IP_RATE_LIMITER.get(limiterId).fetch(new Request("https://ip-rate-limit.internal/check", {
    method: "POST",
    headers: { "X-TermAI-Client-IP": ip },
  }));
}

export { IpRateLimiter, ipRateLimits, RelayHub, PairingBroker };

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method === "GET" && url.pathname === "/health") {
      return Response.json({ ok: true, service: "termai-relay", protocolVersion: 1 });
    }

    if (url.pathname === "/v1/pair") {
      if (request.method !== "POST") return Response.json({ error: "method_not_allowed" }, { status: 405 });
      if (!/^application\\/json(?:;|$)/i.test(request.headers.get("Content-Type") ?? "")) {
        return Response.json({ error: "unsupported_media_type" }, { status: 415 });
      }
      const limitResponse = await checkClientRateLimit(request, env);
      if (!limitResponse.ok) return limitResponse;

      // Content-Length is only an early rejection optimization. The streamed
      // byte counter below remains authoritative for chunked/unknown-length bodies.
      const contentLength = request.headers.get("Content-Length");
      if (contentLength !== null && Number(contentLength) > MAX_PAIR_BODY_BYTES) {
        return Response.json({ error: "request_too_large" }, { status: 413 });
      }

      const bodyRead = await readBodyWithLimit(request, MAX_PAIR_BODY_BYTES);
      if (bodyRead.tooLarge) {
        return Response.json({ error: "request_too_large" }, { status: 413 });
      }
      let body;
      try { body = JSON.parse(bodyRead.text); } catch { body = null; }
      if (!body || typeof body !== "object" || Array.isArray(body) ||
          typeof body.code !== "string" || !/^[0-9]{6}$/.test(body.code)) {
        return Response.json({ error: "invalid_pairing_code" }, { status: 400 });
      }
      const brokerId = env.PAIRING_BROKER.idFromName("global");
      const result = await env.PAIRING_BROKER.get(brokerId).fetch(new Request(
        "https://pairing-broker.internal/internal/pair",
        { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ code: body.code }) },
      ));
      const headers = new Headers(result.headers);
      headers.set("Cache-Control", "no-store");
      headers.set("Pragma", "no-cache");
      if (!headers.has("Content-Type")) headers.set("Content-Type", "application/json; charset=utf-8");
      return new Response(result.body, { status: result.status, headers });
    }

    if (url.pathname !== "/v1/connect") {
      return Response.json({ error: "not_found" }, { status: 404 });
    }

    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return Response.json({ error: "websocket_required" }, { status: 426 });
    }

    // CF-Connecting-IP is set by Cloudflare at the edge. The same global
    // limiter protects both WebSocket setup and short-code pairing requests.
    const limitResponse = await checkClientRateLimit(request, env);
    if (!limitResponse.ok) return limitResponse;

    const gatewayId = url.searchParams.get("gateway_id") ?? "";
    if (!GATEWAY_ID_PATTERN.test(gatewayId)) {
      return Response.json({ error: "invalid_gateway_id" }, { status: 400 });
    }

    const id = env.RELAY_HUB.idFromName(gatewayId);
    return env.RELAY_HUB.get(id).fetch(request);
  },
};
