const GATEWAY_ID_PATTERN = /^[A-Za-z0-9_-]{8,80}$/;
const SESSION_ID_PATTERN = /^[A-Za-z0-9-]{16,80}$/;
const PAIRING_CODE_PATTERN = /^[0-9]{6}$/;
const MAX_GATEWAYS = 16;
const MAX_PAIR_ATTEMPTS_PER_MINUTE = 20;

async function readJson(request, maxBytes = 2048) {
  const text = await request.text();
  if (new TextEncoder().encode(text).byteLength > maxBytes) return null;
  try {
    const value = JSON.parse(text);
    return value && typeof value === "object" && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
}

function jsonError(error, status) {
  return Response.json({ error }, {
    status,
    headers: { "Cache-Control": "no-store", Pragma: "no-cache" },
  });
}

/**
 * Routes the short-code bootstrap request to the only connected Gateway.
 * Gateway IDs are registered by authenticated RelayHub connector sockets.
 * Multiple active Gateways fail closed rather than guessing where a code belongs.
 */
export class PairingBroker {
  constructor(state, env) {
    this.state = state;
    this.env = env;
  }

  async fetch(request) {
    if (request.method !== "POST") return jsonError("method_not_allowed", 405);
    const url = new URL(request.url);
    if (url.pathname === "/internal/register") return this.register(request);
    if (url.pathname === "/internal/unregister") return this.unregister(request);
    if (url.pathname === "/internal/pair") return this.pair(request);
    return jsonError("not_found", 404);
  }

  async register(request) {
    const body = await readJson(request);
    if (!body || !GATEWAY_ID_PATTERN.test(body.gatewayId ?? "") ||
        !SESSION_ID_PATTERN.test(body.sessionId ?? "")) {
      return jsonError("invalid_gateway_registration", 400);
    }
    const gateways = await this.state.storage.get("active_gateways") ?? [];
    const next = gateways.filter((entry) => entry.gatewayId !== body.gatewayId);
    next.push({
      gatewayId: body.gatewayId,
      sessionId: body.sessionId,
      supportsCodePairing: body.supportsCodePairing === true,
    });
    if (next.length > MAX_GATEWAYS) return jsonError("gateway_capacity", 429);
    await this.state.storage.put("active_gateways", next);
    return new Response(null, { status: 204 });
  }

  async unregister(request) {
    const body = await readJson(request);
    if (!body || !GATEWAY_ID_PATTERN.test(body.gatewayId ?? "") ||
        !SESSION_ID_PATTERN.test(body.sessionId ?? "")) {
      return jsonError("invalid_gateway_registration", 400);
    }
    const gateways = await this.state.storage.get("active_gateways") ?? [];
    const next = gateways.filter((entry) =>
      entry.gatewayId !== body.gatewayId || entry.sessionId !== body.sessionId);
    await this.state.storage.put("active_gateways", next);
    return new Response(null, { status: 204 });
  }

  async pair(request) {
    const body = await readJson(request, 1024);
    if (!body || !PAIRING_CODE_PATTERN.test(body.code ?? "")) {
      return jsonError("invalid_pairing_code", 400);
    }

    const gateways = await this.state.storage.get("active_gateways") ?? [];
    const online = [];
    const stale = [];
    for (const entry of gateways) {
      const hub = this.env.RELAY_HUB.get(this.env.RELAY_HUB.idFromName(entry.gatewayId));
      try {
        const status = await hub.fetch("https://relay-hub.internal/internal/status");
        const value = status.ok ? await status.json() : null;
        if (value?.connected === true) online.push(entry);
        else stale.push(entry);
      } catch {
        stale.push(entry);
      }
    }
    if (stale.length) {
      const staleSessions = new Set(stale.map((entry) => entry.gatewayId + ":" + entry.sessionId));
      await this.state.storage.put("active_gateways", gateways.filter((entry) =>
        !staleSessions.has(entry.gatewayId + ":" + entry.sessionId)));
    }

    if (online.length === 0) return jsonError("gateway_offline", 503);
    if (online.length !== 1) return jsonError("multiple_gateways_online", 409);
    if (online[0].supportsCodePairing !== true) {
      return jsonError("connector_upgrade_required", 426);
    }

    const now = Date.now();
    const budget = await this.state.storage.get("pair_attempt_budget");
    const window = budget && now - budget.windowStartedAt < 60_000
      ? budget
      : { windowStartedAt: now, count: 0 };
    if (window.count >= MAX_PAIR_ATTEMPTS_PER_MINUTE) {
      return jsonError("pairing_rate_limited", 429);
    }
    await this.state.storage.put("pair_attempt_budget", {
      windowStartedAt: window.windowStartedAt,
      count: window.count + 1,
    });

    const gateway = online[0];
    const hub = this.env.RELAY_HUB.get(this.env.RELAY_HUB.idFromName(gateway.gatewayId));
    return hub.fetch(new Request(
      "https://relay-hub.internal/internal/pair?gateway_id=" + encodeURIComponent(gateway.gatewayId),
      {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ code: body.code }),
      },
    ));
  }
}
