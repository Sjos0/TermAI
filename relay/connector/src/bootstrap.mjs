import { loadOrCreateGatewayIdentity } from "./crypto.mjs";

function required(env, name) {
  const value = env[name]?.trim();
  if (!value) throw new Error("missing_required_environment:" + name);
  return value;
}

export function createConnectorConfig(env = process.env) {
  const relayUrl = required(env, "TERMAI_RELAY_URL");
  const connectorToken = required(env, "TERMAI_RELAY_CONNECTOR_TOKEN");
  if (connectorToken.length < 32 || connectorToken.length > 256) {
    throw new Error("invalid_connector_token_length");
  }
  const stateDir = env.TERMAI_STATE_DIR?.trim() || "/var/lib/termai-relay";
  const identity = loadOrCreateGatewayIdentity(stateDir);
  const gatewayId = env.TERMAI_GATEWAY_ID?.trim() || "gw_" + identity.fingerprint.slice(0, 32);
  if (!/^[A-Za-z0-9_-]{8,80}$/.test(gatewayId)) throw new Error("invalid_gateway_id");
  return {
    relayUrl,
    connectorToken,
    gatewayId,
    gatewayBaseUrl: env.TERMAI_GATEWAY_URL?.trim() || "http://127.0.0.1:8765",
    identity,
    stateDir,
  };
}
