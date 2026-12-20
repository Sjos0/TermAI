# TermAI outbound relay connector

This process dials the Cloudflare Worker over WSS and proxies only to the existing Gateway at `127.0.0.1:8765`. It does not open an inbound listener. The Gateway remains authoritative for pairing, tokens, sessions, approvals and streaming.

The relay protocol accepts encrypted frames up to 2 MiB + 64 KiB in both directions (including the encrypted application envelope). A gateway accepts one authenticated client at a time; a second device is rejected with `client_already_connected` until the active device disconnects. This keeps the connector single cryptographic session bound to exactly one client.

## Configuration

Create `/etc/termai-relay/connector.env` with root ownership, group `ubuntu`, and mode `0640`:

```sh
TERMAI_RELAY_URL=wss://termai-relay.<account-subdomain>.workers.dev/v1/connect
TERMAI_RELAY_CONNECTOR_TOKEN=<32-or-more-random-characters>
TERMAI_GATEWAY_URL=http://127.0.0.1:8765
```

Do not commit or paste the connector token. `TERMAI_GATEWAY_ID` is optional; when omitted it is derived from the persistent Ed25519 identity stored in `/var/lib/termai-relay`.

## Local validation

```sh
npm test
```

## systemd

Install the unit from `../systemd/termai-relay-connector.service` after deploying this directory to `/opt/termai/relay/connector`. The unit is deliberately not enabled or started by this repository change. It requires the existing `termai-gateway.service` and a configured environment file. Then an operator with VPS authority may run `systemctl daemon-reload && systemctl enable --now termai-relay-connector.service`.

## Worker deployment

The Worker package is ready for a single deployment command once a Cloudflare account and the two secrets are available:

```sh
export CLOUDFLARE_API_TOKEN=... CLOUDFLARE_ACCOUNT_ID=... RELAY_CONNECTOR_TOKEN=...
../worker/deploy-with-secret.sh
```

The script configures the Worker secret and deploys. Use the exact same `RELAY_CONNECTOR_TOKEN` in `/etc/termai-relay/connector.env`. No Cloudflare credentials or relay secrets are stored in this repository.

## Six-digit code pairing (Android)

The current TermAI Remoto app can pair without scanning a terminal QR code:

1. Keep the Gateway and this authenticated connector online.
2. Start the Gateway's normal one-time pairing flow and read its six-digit code.
3. In TermAI Remoto, keep the relay HTTPS base URL configured and enter the six digits in the pairing-code field. The app posts the code to `POST /v1/pair`; it does not need the QR invite URI.
4. The Worker routes the request only when exactly one authenticated Gateway is online. The connector exchanges the code with the local Gateway at `127.0.0.1:8765`, registers a short-lived relay grant, and returns the access token plus invite to the app. The app then connects over WSS and stores the resulting credentials using Android secure storage.

The code-only endpoint requires a connector build advertising the `pair-code` capability. Older connectors remain compatible with the existing QR invite flow, but receive `connector_upgrade_required` for code-only requests until upgraded. If multiple Gateways are online, pairing fails closed with `multiple_gateways_online`; keep only the intended Gateway connected. The Worker also rate-limits code attempts (5 per client IP per minute and 20 per Worker per minute).

## Invite

For older app versions or manual fallback, `npm run invite` prints a `termai://pair?...` one-time invite URI. It includes a short-lived relay grant and the pinned Gateway public identity; treat it as sensitive and share it only through the intended QR/pairing channel. The current Android code-only flow does not require this URI or a QR scan.
