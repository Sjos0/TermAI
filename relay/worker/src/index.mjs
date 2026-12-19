import { RelayHub } from "./relay-hub.mjs";
import { IpRateLimiter, ipRateLimits } from "./ip-rate-limiter.mjs";

const GATEWAY_ID_PATTERN = /^[a-zA-Z0-9_-]{8,80}$/;

export { IpRateLimiter, ipRateLimits, RelayHub };

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method === "GET" && url.pathname === "/health") {
      return Response.json({ ok: true, service: "termai-relay", protocolVersion: 1 });
    }

    if (url.pathname !== "/v1/connect") {
      return Response.json({ error: "not_found" }, { status: 404 });
    }

    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return Response.json({ error: "websocket_required" }, { status: 426 });
    }

    // CF-Connecting-IP is set by Cloudflare at the edge. The global limiter
    // runs before gateway_id is used to address a per-Gateway Durable Object.
    // Missing IP metadata shares a fail-closed bucket instead of trusting
    // caller-controlled forwarding headers.
    const ip = request.headers.get("CF-Connecting-IP") || "unknown";
    const limiterId = env.IP_RATE_LIMITER.idFromName("global");
    const limitResponse = await env.IP_RATE_LIMITER.get(limiterId).fetch(
      new Request("https://ip-rate-limit.internal/check", {
        method: "POST",
        headers: { "X-TermAI-Client-IP": ip },
      }),
    );
    if (!limitResponse.ok) return limitResponse;

    const gatewayId = url.searchParams.get("gateway_id") ?? "";
    if (!GATEWAY_ID_PATTERN.test(gatewayId)) {
      return Response.json({ error: "invalid_gateway_id" }, { status: 400 });
    }

    const id = env.RELAY_HUB.idFromName(gatewayId);
    return env.RELAY_HUB.get(id).fetch(request);
  },
};
