import { RelayHub } from "./relay-hub.mjs";

const GATEWAY_ID_PATTERN = /^[a-zA-Z0-9_-]{8,80}$/;

export { RelayHub };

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

    const gatewayId = url.searchParams.get("gateway_id") ?? "";
    if (!GATEWAY_ID_PATTERN.test(gatewayId)) {
      return Response.json({ error: "invalid_gateway_id" }, { status: 400 });
    }

    const id = env.RELAY_HUB.idFromName(gatewayId);
    return env.RELAY_HUB.get(id).fetch(request);
  },
};
