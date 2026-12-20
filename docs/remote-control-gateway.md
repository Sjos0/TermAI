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

### Outbound HTTPS trust store

The headless Copas/LuaSec provider transport verifies both the certificate chain and the
requested hostname. It resolves CA roots in this order:

1. Per-request cafile / capath options.
2. SSL_CERT_FILE / SSL_CERT_DIR environment variables.
3. CURL_CA_BUNDLE or REQUESTS_CA_BUNDLE as CA-file overrides.
4. A readable PEM bundle at a known platform path (Termux, common Linux distributions,
   macOS/Homebrew, or common OpenSSL-for-Windows locations).

An explicitly configured CA path is not silently replaced when it is invalid; the TLS
handshake fails closed. If the platform has no discoverable PEM bundle, configure
SSL_CERT_FILE (and optionally SSL_CERT_DIR) to a trusted CA bundle/directory. On
Windows, LuaSec/OpenSSL does not automatically import the Windows certificate store, so
a PEM bundle must be provided when no OpenSSL bundle is installed. Do not disable peer
verification or hostname checks to work around a missing trust store.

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
`--pair` to pair another device. By default, paired devices do not receive
`models:write`. The host operator must explicitly add `--allow-model-change` to the
pairing command to let that device change the global primary model; this elevated scope
is independent of `messages:write`. Use `TermAI gateway device list` to inspect paired
devices and `TermAI gateway device revoke <device-id> --confirm` to revoke one locally.

## Public HTTPS bridge on a VPS

Keep the Gateway bound to loopback at `127.0.0.1:8765`. The Viaduct process is the
only public ingress and must forward directly to that port; never point it at the
Vault API (`8766`), a dashboard, Nginx, or another local application.

The dedicated stable subdomain for this deployment is
`termai-gateway-sjos0-live.sg.viaduct.sh`, requested with Viaduct's `--name termai-gateway-sjos0-live` option. The bridge uses `--pool-size 8` rather than the CLI default of 40 idle data connections to keep the small VPS tunnel footprint bounded. The CLI rejects combining `--name` and `--pin`; the service uses the named subdomain so the same host is requested on service restarts. The tunnel uses the Singapore region because the New York and London edge hosts returned an unrelated upstream during validation. The previous shared hostname
`termai-remote.nyc.viaduct.sh` was observed routing to an unrelated upstream and
must not be used by clients. The
traffic inspector logs only method, path, status, and duration; it does not
record request headers or bearer tokens.

Install or update the bridge and its monitor from the repository root:

```sh
sudo ./scripts/install_public_gateway_bridge.sh
```

The systemd bridge waits for the local Gateway HTTP listener before opening the
tunnel, is bound to the lifecycle of `termai-gateway.service`, and uses a
bounded restart policy. The monitor timer checks every minute that both the
loopback and public HTTPS endpoints identify as the TermAI Gateway. If the
bridge unit is inactive, the monitor starts it; if the public hostname resolves
to a different upstream while the bridge is active, it records an unhealthy
diagnostic rather than blindly restarting a tunnel that may not own that name.
A Caddy 404/502 edge response triggers at most one controlled bridge restart
per five-minute cooldown window, followed by a fresh health/auth probe. The
scheduled GitHub Actions smoke check independently probes the public URL
from a hosted runner every five minutes.

The current health contract requires authentication. A request without a
bearer token is expected to return HTTP 401 with
`WWW-Authenticate: Bearer realm="TermAI Gateway"` and
`{"error":{"code":"invalid_token"}}`. The monitor uses this deliberate
unauthenticated response to identify the Gateway without storing or logging a
device token. The one-time public pairing smoke uses a five-digit sentinel, which cannot
match an active six-digit pairing code, and expects a Gateway-specific pairing
validation response. Scheduled monitoring never submits pairing requests or
consumes live pairing codes. A Host-not-trusted response or the Humanoid Dance
Portal headers are an upstream mismatch, not a Gateway response.

To inspect supervision without exposing credentials:

```sh
systemctl status termai-gateway.service termai-public-bridge.service
systemctl status termai-public-bridge-monitor.timer
journalctl -u termai-public-bridge.service -u termai-public-bridge-monitor.service --since today
```

The monitor never logs response bodies, pairing codes, bearer tokens, or
Authorization headers. It retains Caddy 404/502 responses and curl transport
failures (HTTP status 000) across the entire public probe window, so a later
successful 401 cannot hide an earlier edge failure. It also checks the public
pairing POST route with a deliberately malformed five-digit sentinel; the
expected invalid-code response confirms route reachability without consuming a
real pairing code. Caddy errors or transport failures on that POST trigger the
same bounded recovery path. Before restarting, the monitor checks whether the
named Viaduct tunnel is still active; an active tunnel suppresses a restart so
a transient Caddy edge error does not create a restart loop. When the tunnel is
absent, the monitor restarts the bridge at most once per five-minute cooldown,
waits for public-route propagation, and requires three consecutive complete
health/auth probe sets plus a successful pairing-route check before reporting
recovery. A non-Gateway upstream identity mismatch still suppresses blind
restarts.

## Protocol v1 surface

| Method | Path | Scope | Purpose |
|---|---|---|---|
| GET | `/health` | `sessions:read` | Authenticated Gateway health and identity |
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


## TermAI Remoto app compatibility routes (Issue #389)

The app-facing routes are a thin compatibility adapter over the same Gateway,
runtime scheduler, session store, approval store and model configuration. They
do not start a second server or runtime. Every route below requires the
device Bearer token issued by Gateway pairing; there is no static app token.
The default bind remains 127.0.0.1.

| Method and route | Required scope | Result |
| --- | --- | --- |
| GET /health | sessions:read | { "ok": true, "termai": "<version>" } |
| GET /sessions | sessions:read | Session IDs, derived titles, last activity and previews |
| POST /sessions | messages:write | Creates a real TermAI session and returns { "id": "..." } |
| GET /sessions/{id}/messages | sessions:read | Persisted messages for the selected session |
| POST /sessions/{id}/messages | messages:write | Starts the existing runtime turn and streams SSE on this response |
| POST /sessions/{id}/stop | messages:write | Requests cooperative cancellation of the active run in that session |
| POST /approvals/{id} | approvals:decide | Resolves the pending approval as approved or denied |
| GET /models | sessions:read | Sanitized provider/model catalog and primary marker |
| POST /models/primary | messages:write | Changes the actual primary model and current session model |

Request bodies:

- Message: { "content": "..." }
- Approval: { "approved": true } or { "approved": false }
- Primary model: { "provider": "provider-id", "model": "model-id" }

SSE events emitted by POST /sessions/{id}/messages are token, tool,
approval_request, done, and error. Each JSON data payload includes run_id,
session_id and timestamp when supplied by the runtime; approval_request also
includes approval_id. Runtime cursor values are included as SSE id values
when available. The
adapter subscribes before starting the turn, so early deltas are not lost.
It reuses the Gateway's SSE encoder and heartbeat. The app contract does not
define a POST-stream resume operation; clients that need cursor replay and
snapshot recovery must use the versioned /api/v1/events transport.

The runtime remains globally serialized. A second message or session creation
while a run is active returns 409 (session_busy/runtime_busy); this is
intentional and does not claim per-session parallel execution. stop only
requests the existing cooperative cancellation; it does not terminate an
external process forcibly.

Approval IDs are looked up in the existing pending-approval store and then
decided against the associated session/run. The first decision wins; repeating
the same decision is idempotent, a conflicting decision returns 409, and a
decision arriving after cancellation is rejected. The approval backend checks
the decision before cancellation, then checks cancellation again immediately
before releasing an approved tool callback.

Model responses expose provider/model identifiers and primary flags only.
Provider URLs, API keys and key metadata are not returned. Changing the
primary model updates the existing model store, config and active session.

### Reproducible lightweight measurements

Do not infer runtime cost from the adapter's source size. Record the exact Lua
and LuaRocks versions, installed rock versions and installed-tree size on the
target host. For a same-host comparison, measure the TermAI process without
Gateway, with Gateway idle, and with four idle SSE clients; record
/proc/<pid>/status VmRSS at each point. For latency, use at least 100
authenticated local JSON requests with curl -w and monotonic timestamps;
report p50/p95. For SSE, record request acceptance to first token event
separately from provider inference time. The targets are <=8 MiB incremental
idle RSS, <=16 MiB with four SSE clients, <=25 ms local JSON p95, and <=100 ms
to first SSE event (excluding provider inference). These are targets, not
claims about an unmeasured environment. The adapter adds no LuaRocks
dependencies beyond the Copas/LuaSec/LuaOpenSSL foundation already required by
the Gateway.


### Quick app requests

Set BASE_URL to the configured local Gateway address and TOKEN to the paired
device token. Do not put the token in shell history or logs.

~~~bash
BASE_URL=http://127.0.0.1:8765
AUTH="Authorization: Bearer $TOKEN"

curl -fsS -H "$AUTH" "$BASE_URL/health"
SESSION_ID=$(curl -fsS -X POST -H "$AUTH" "$BASE_URL/sessions" | jq -r .id)
curl -fsS -H "$AUTH" "$BASE_URL/sessions"
curl -fsS -H "$AUTH" "$BASE_URL/sessions/$SESSION_ID/messages"

curl -N -X POST -H "$AUTH" -H "Content-Type: application/json" \
  -d '{"content":"Olá, TermAI"}' "$BASE_URL/sessions/$SESSION_ID/messages"

curl -fsS -X POST -H "$AUTH" -H "Content-Type: application/json" \
  -d '{"approved":true}' "$BASE_URL/approvals/$APPROVAL_ID"
curl -fsS -X POST -H "$AUTH" -H "Content-Type: application/json" \
  -d '{"provider":"demo","model":"m1"}' "$BASE_URL/models/primary"
curl -fsS -H "$AUTH" "$BASE_URL/models"
curl -fsS -X POST -H "$AUTH" "$BASE_URL/sessions/$SESSION_ID/stop"
~~~

### Measurement snapshot (VPS, 2026-12-19)

The adapter adds zero LuaRocks dependencies (0 packages, 0 bytes added). The
existing host dependency baseline is partial: dpkg reports LuaSec at 363 KiB
and LuaSocket at 815 KiB installed size; LuaOpenSSL/luaossl has 282,625 bytes
of installed module files and a 416,551-byte LuaRocks registry directory.
Copas 4.12 is not installed on this host, so the full Gateway dependency
footprint and live Copas/TCP metrics cannot be claimed from this environment.

After loading the TermAI/Gateway primitives, loading the app facade, adapter
and event stream code changed RSS from 4,436 KiB to 4,436 KiB (0 KiB RSS
delta at the OS page granularity); Lua heap increased by 23.16 KiB. Across
1,000 in-process authenticated GET /health dispatches, CPU dispatch latency
was p50 0.0120 ms and p95 0.0190 ms. This excludes TCP, Copas scheduling and
network latency; it is not the local HTTP p95.

The Copas integration spec now measures 100 real loopback GET /health
requests (p50/p95), 100 POST-stream first-token samples (p50/p95), and RSS
with four idle SSE clients. Those measurements are emitted by the Gateway
integration CI job. The target-host curl benchmark can also be run with
scripts/measure_gateway_http.sh after setting TOKEN and, if needed, BASE_URL. They remain unmeasured on this
VPS because Copas 4.12 is absent; the adapter does not claim the RSS or
latency targets until that CI run supplies the numbers.
