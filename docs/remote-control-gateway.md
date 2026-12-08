# TermAI Remote Control Gateway

The Remote Control Gateway runs inside the TermAI process. The Android app is a remote
client; model calls, agents, sessions, tools and permission decisions remain on the host.

## Linux VPS dependencies

Install Lua 5.4, LuaRocks and the native build headers, then install the optional Gateway
transport and cryptography rocks:

```sh
sudo apt-get update
sudo apt-get install -y lua5.4 liblua5.4-dev luarocks libssl-dev
sudo luarocks --lua-version=5.4 install copas
sudo luarocks --lua-version=5.4 install luasec
sudo luarocks --lua-version=5.4 install luaossl
```

Copas provides the cooperative TCP dispatcher; LuaSocket provides sockets, LuaSec provides
TLS, and luaossl provides secure random bytes and SHA-256. These dependencies are required
only when the Gateway is explicitly started. Ordinary TUI and `TermAI run` startup do not
open a listener.

## Start and pair an Android device

For a local-only smoke test:

```sh
TermAI gateway start --pair --device-name "Android"
```

For a VPS listener reachable through a private network/VPN, provide a certificate and key:

```sh
TermAI gateway start \
  --host 0.0.0.0 --port 8765 \
  --tls-cert /etc/termai/gateway.crt \
  --tls-key /etc/termai/gateway.key \
  --pair --device-name "Android"
```

The command runs in the foreground. It does not install a daemon or configure autostart.
The default bind is `127.0.0.1:8765`; any non-loopback bind fails closed unless both TLS
files are supplied. Configure the VPS firewall/VPN so only intended clients can reach the
port. Do not expose an unencrypted listener to the network.

When `--pair` is present, the local operator sees a six-digit code. It expires after five
minutes, is kept only in Gateway memory, and can be exchanged once. The Android client
sends it to `POST /api/v1/pair` over the same TLS connection and receives a bearer token.
Pairing attempts are limited to five per peer per minute. Restart the Gateway with
`--pair` to pair another device. Use `TermAI gateway device list` to inspect paired
devices and `TermAI gateway device revoke <device-id> --confirm` to revoke one locally.

## Protocol v1 surface

| Method | Path | Scope | Purpose |
|---|---|---|---|
| GET | `/health` | Public | Minimal process health |
| POST | `/api/v1/pair` | Pair code + rate limit | Exchange one-time code for device token |
| GET | `/api/v1/capabilities` | `sessions:read` | Runtime feature flags |
| GET | `/api/v1/sessions` | `sessions:read` | List sessions |
| GET | `/api/v1/sessions/current` | `sessions:read` | Current runtime snapshot |
| GET | `/api/v1/sessions/{id}/snapshot` | `sessions:read` | Session snapshot |
| POST | `/api/v1/sessions/{id}/runs` | `messages:write` | Submit a user message; returns 202 |
| GET | `/api/v1/sessions/{id}/runs/{runId}` | `sessions:read` | Read a run receipt |
| POST | `/api/v1/sessions/{id}/runs/{runId}/cancel` | `messages:write` | Cooperatively cancel an active run |
| GET | `/api/v1/sessions/{id}/approvals` | `sessions:read` | List pending approvals |
| POST | `/api/v1/sessions/{id}/approvals/{approvalId}/decision` | `approvals:decide` | Apply an explicit approval decision |
| GET | `/api/v1/events` | `events:read` | SSE with cursor replay and snapshot recovery |

Authenticated requests use `Authorization: Bearer <token>`. The Gateway returns the raw
token only in the successful pairing response; the token store persists its digest, not the
raw token. Treat the pairing code and bearer token as secrets.

The current P0 runtime context supports the active session only. Session creation/selection,
multiple concurrent sessions, WebSocket, remote arbitrary configuration, daemon installation
and P1/P2 administrative capabilities remain deferred. A client must use the snapshot and
event cursor after reconnecting; a disconnected client does not cancel a running turn.
