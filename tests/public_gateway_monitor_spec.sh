#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
monitor="$repo_root/scripts/monitor_public_gateway.sh"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
bin_dir="$tmp_dir/bin"
mkdir -p "$bin_dir" "$tmp_dir/state"

cat > "$bin_dir/curl" <<'CURL'
#!/usr/bin/env bash
headers=""
body=""
url=""
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --dump-header) headers="$2"; shift 2 ;;
    --output) body="$2"; shift 2 ;;
    --write-out) shift 2 ;;
    http*) url="$1"; shift ;;
    *) shift ;;
  esac
done

status=401
header='HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Bearer realm="TermAI Gateway"\r\nContent-Type: application/json\r\n\r\n'
response='{"error":{"code":"invalid_token"}}'
if [[ "$url" == *"127.0.0.1"* && "${FAKE_LOCAL_BAD:-0}" == "1" ]]; then
  status=500
  header='HTTP/1.1 500 Internal Server Error\r\nServer: waitress\r\n\r\n'
  response='{"error":"not_gateway"}'
elif [[ "$url" != *"127.0.0.1"* ]]; then
  count=0
  [[ -r "$FAKE_CURL_COUNT_FILE" ]] && read -r count < "$FAKE_CURL_COUNT_FILE"
  count=$((count + 1))
  printf '%s\n' "$count" > "$FAKE_CURL_COUNT_FILE"
  if [[ "$url" == */api/v1/pair ]] && \
     [[ "${FAKE_PUBLIC_PAIR_TRANSPORT_FAIL_ONCE:-0}" == "1" ]] && \
     [[ ! -e "$FAKE_PAIR_FAILURE_FILE" ]]; then
    : > "$FAKE_PAIR_FAILURE_FILE"
    exit 28
  fi
  if [[ "$url" == */api/v1/pair ]] && \
     [[ "${FAKE_PUBLIC_PAIR_502_ONCE:-0}" == "1" ]] && \
     [[ ! -e "$FAKE_PAIR_FAILURE_FILE" ]]; then
    : > "$FAKE_PAIR_FAILURE_FILE"
    status=502
    header='HTTP/1.1 502 Bad Gateway\r\nServer: Caddy\r\n\r\n'
    response='upstream unavailable'
  elif [[ "${FAKE_PUBLIC_TRANSPORT_FAIL_ALWAYS:-0}" == "1" || ("${FAKE_PUBLIC_TRANSPORT_FAIL_ONCE:-0}" == "1" && "$count" -eq 1) ]]; then
    exit 28
  fi
  if [[ "${FAKE_PUBLIC_404_ALWAYS:-0}" == "1" || ("${FAKE_PUBLIC_404_ONCE:-0}" == "1" && "$count" -eq 1) ]]; then
    status=404
    header='HTTP/1.1 404 Not Found\r\nVia: 1.1 Caddy\r\n\r\n'
    response='404 page not found'
  elif [[ "${FAKE_PUBLIC_502_ALWAYS:-0}" == "1" || ("${FAKE_PUBLIC_502_ONCE:-0}" == "1" && "$count" -eq 1) ]]; then
    status=502
    header='HTTP/1.1 502 Bad Gateway\r\nServer: Caddy\r\n\r\n'
    response='upstream unavailable'
  elif [[ "${FAKE_PUBLIC_BAD:-0}" == "1" ]]; then
    status=400
    header='HTTP/1.1 400 Bad Request\r\nServer: waitress\r\nx-dance-release: g1-portal-test\r\n\r\n'
    response='{"error":"host_not_trusted"}'
  elif [[ "$url" == */api/v1/pair ]]; then
    response='{"error":{"code":"invalid_pairing_code"}}'
  fi
fi

printf '%b' "$header" > "$headers"
printf '%s' "$response" > "$body"
printf '%s' "$status"
CURL
cat > "$bin_dir/systemctl" <<'SYSTEMCTL'
#!/usr/bin/env bash
if [[ "$1" == "is-active" ]]; then
  service="${3:-}"
  if [[ "$service" == "termai-public-bridge.service" && "${FAKE_BRIDGE_INACTIVE:-0}" == "1" ]]; then
    exit 3
  fi
  exit 0
fi
if [[ "$1" == "start" && "$2" == "termai-public-bridge.service" ]]; then
  printf '%s\n' "start $2" >> "$FAKE_SYSTEMCTL_LOG"
  [[ "${FAKE_START_FAIL:-0}" != "1" ]]
  exit
fi
if [[ "$1" == "restart" && "$2" == "termai-public-bridge.service" ]]; then
  printf '%s\n' "restart $2" >> "$FAKE_SYSTEMCTL_LOG"
  [[ "${FAKE_RESTART_FAIL:-0}" != "1" ]]
  exit
fi
exit 1
SYSTEMCTL
cat > "$bin_dir/logger" <<'LOGGER'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_LOG_FILE"
LOGGER
chmod +x "$bin_dir/curl" "$bin_dir/systemctl" "$bin_dir/logger"
fake_viaduct="$tmp_dir/fake-viaduct"
cat > "$fake_viaduct" <<'EOF'
#!/usr/bin/env bash
if [[ "${FAKE_TUNNEL_ACTIVE:-0}" == "1" ]]; then
  printf '%s\n' 'NAME PORT URL UP PID' 'termai-gateway-sjos0-live 8765 https://termai-gateway-sjos0-live.sg.viaduct.sh 1m 1234'
else
  printf '%s\n' 'No active tunnels on this machine'
fi
EOF
chmod +x "$fake_viaduct"

export PATH="$bin_dir:$PATH"
export TERMAI_VIADUCT_BIN="$fake_viaduct"
export TERMAI_PUBLIC_RECOVERY_STARTUP_GRACE=0
export CURL_BIN=curl SYSTEMCTL_BIN=systemctl LOGGER_BIN=logger
export FAKE_SYSTEMCTL_LOG="$tmp_dir/systemctl.log"
export FAKE_LOG_FILE="$tmp_dir/monitor.log"
export FAKE_CURL_COUNT_FILE="$tmp_dir/curl-count"
export FAKE_PAIR_FAILURE_FILE="$tmp_dir/pair-failure"
export TERMAI_MONITOR_STATE_DIR="$tmp_dir/state"
export TERMAI_PUBLIC_PROBE_RETRIES=1 TERMAI_PUBLIC_PROBE_DELAY=0
export TERMAI_PUBLIC_RECOVERY_RETRIES=3 TERMAI_PUBLIC_RECOVERY_DELAY=0
export TERMAI_PUBLIC_RECOVERY_CONFIRMATIONS=2

: > "$FAKE_SYSTEMCTL_LOG"; : > "$FAKE_LOG_FILE"; rm -f "$FAKE_CURL_COUNT_FILE"
if ! "$monitor"; then echo "expected healthy Gateway probe to pass" >&2; exit 1; fi
[[ ! -s "$FAKE_SYSTEMCTL_LOG" ]] || { echo "unexpected bridge restart" >&2; exit 1; }

: > "$FAKE_SYSTEMCTL_LOG"; : > "$FAKE_LOG_FILE"; rm -f "$FAKE_CURL_COUNT_FILE"
if FAKE_PUBLIC_BAD=1 "$monitor"; then echo "expected public upstream mismatch to fail" >&2; exit 1; fi
grep -Fq "no blind restart attempted" "$FAKE_LOG_FILE"
[[ ! -s "$FAKE_SYSTEMCTL_LOG" ]] || { echo "public mismatch must not cause a blind restart" >&2; exit 1; }

: > "$FAKE_SYSTEMCTL_LOG"; : > "$FAKE_LOG_FILE"; rm -f "$FAKE_CURL_COUNT_FILE"
if FAKE_LOCAL_BAD=1 "$monitor"; then echo "expected local Gateway identity mismatch to fail" >&2; exit 1; fi
[[ ! -s "$FAKE_SYSTEMCTL_LOG" ]] || { echo "local failure must not start the bridge" >&2; exit 1; }

: > "$FAKE_SYSTEMCTL_LOG"; : > "$FAKE_LOG_FILE"; rm -f "$FAKE_CURL_COUNT_FILE"
if ! FAKE_BRIDGE_INACTIVE=1 "$monitor"; then echo "expected inactive bridge recovery to pass" >&2; exit 1; fi
grep -Fq "start termai-public-bridge.service" "$FAKE_SYSTEMCTL_LOG"

: > "$FAKE_SYSTEMCTL_LOG"; : > "$FAKE_LOG_FILE"; rm -f "$FAKE_CURL_COUNT_FILE" "$tmp_dir/state/last-bridge-restart"
if ! TERMAI_PUBLIC_PROBE_RETRIES=2 FAKE_PUBLIC_502_ONCE=1 "$monitor"; then echo "expected transient Caddy 502 recovery to pass" >&2; exit 1; fi
grep -Fq "restart termai-public-bridge.service" "$FAKE_SYSTEMCTL_LOG"
grep -Fq "recovered: public Gateway health/auth/pairing routes restored" "$FAKE_LOG_FILE"

: > "$FAKE_SYSTEMCTL_LOG"; : > "$FAKE_LOG_FILE"; rm -f "$FAKE_CURL_COUNT_FILE" "$FAKE_PAIR_FAILURE_FILE" "$tmp_dir/state/last-bridge-restart"
if ! FAKE_PUBLIC_PAIR_502_ONCE=1 "$monitor"; then echo "expected transient pairing-route Caddy 502 recovery to pass" >&2; exit 1; fi
grep -Fq "restart termai-public-bridge.service" "$FAKE_SYSTEMCTL_LOG"
grep -Fq "recovered: public Gateway health/auth/pairing routes restored" "$FAKE_LOG_FILE"

: > "$FAKE_SYSTEMCTL_LOG"; : > "$FAKE_LOG_FILE"; rm -f "$FAKE_CURL_COUNT_FILE" "$FAKE_PAIR_FAILURE_FILE" "$tmp_dir/state/last-bridge-restart"
if ! FAKE_PUBLIC_PAIR_TRANSPORT_FAIL_ONCE=1 "$monitor"; then echo "expected pairing-route transport recovery to pass" >&2; exit 1; fi
grep -Fq "restart termai-public-bridge.service" "$FAKE_SYSTEMCTL_LOG"
grep -Fq "recovered: public Gateway health/auth/pairing routes restored" "$FAKE_LOG_FILE"

: > "$FAKE_SYSTEMCTL_LOG"; : > "$FAKE_LOG_FILE"; rm -f "$FAKE_CURL_COUNT_FILE" "$tmp_dir/state/last-bridge-restart"
if ! TERMAI_PUBLIC_PROBE_RETRIES=2 FAKE_PUBLIC_TRANSPORT_FAIL_ONCE=1 "$monitor"; then echo "expected transient public transport failure recovery to pass" >&2; exit 1; fi
grep -Fq "restart termai-public-bridge.service" "$FAKE_SYSTEMCTL_LOG"
grep -Fq "recovered: public Gateway health/auth/pairing routes restored" "$FAKE_LOG_FILE"

: > "$FAKE_SYSTEMCTL_LOG"; : > "$FAKE_LOG_FILE"; rm -f "$FAKE_CURL_COUNT_FILE" "$tmp_dir/state/last-bridge-restart"
if ! FAKE_PUBLIC_404_ONCE=1 "$monitor"; then echo "expected Caddy 404 route recovery to pass" >&2; exit 1; fi
grep -Fq "restart termai-public-bridge.service" "$FAKE_SYSTEMCTL_LOG"
grep -Fq "recovered: public Gateway health/auth/pairing routes restored" "$FAKE_LOG_FILE"

: > "$FAKE_SYSTEMCTL_LOG"; : > "$FAKE_LOG_FILE"; rm -f "$FAKE_CURL_COUNT_FILE"
date +%s > "$tmp_dir/state/last-bridge-restart"
if FAKE_PUBLIC_502_ALWAYS=1 "$monitor"; then echo "expected cooldown to preserve unhealthy result" >&2; exit 1; fi
grep -Fq "restart cooldown active" "$FAKE_LOG_FILE"
[[ ! -s "$FAKE_SYSTEMCTL_LOG" ]] || { echo "cooldown must prevent another restart" >&2; exit 1; }

: > "$FAKE_SYSTEMCTL_LOG"; : > "$FAKE_LOG_FILE"; rm -f "$FAKE_CURL_COUNT_FILE"
date +%s > "$tmp_dir/state/last-bridge-restart"
if FAKE_PUBLIC_TRANSPORT_FAIL_ALWAYS=1 "$monitor"; then echo "expected transport cooldown to preserve unhealthy result" >&2; exit 1; fi
grep -Fq "public edge failure (public transport failure (curl status 000)); bridge restart cooldown active" "$FAKE_LOG_FILE"
[[ ! -s "$FAKE_SYSTEMCTL_LOG" ]] || { echo "transport cooldown must prevent another restart" >&2; exit 1; }

: > "$FAKE_SYSTEMCTL_LOG"; : > "$FAKE_LOG_FILE"; rm -f "$FAKE_CURL_COUNT_FILE"
date +%s > "$tmp_dir/state/last-bridge-restart"
if FAKE_PUBLIC_404_ALWAYS=1 "$monitor"; then echo "expected Caddy 404 cooldown to preserve unhealthy result" >&2; exit 1; fi
grep -Fq "public edge failure (Caddy 404); bridge restart cooldown active" "$FAKE_LOG_FILE"
[[ ! -s "$FAKE_SYSTEMCTL_LOG" ]] || { echo "404 cooldown must prevent another restart" >&2; exit 1; }

: > "$FAKE_SYSTEMCTL_LOG"; : > "$FAKE_LOG_FILE"; rm -f "$FAKE_CURL_COUNT_FILE"
date -d '6 minutes ago' +%s > "$tmp_dir/state/last-bridge-restart"
if FAKE_PUBLIC_502_ALWAYS=1 "$monitor"; then echo "expected persistent Caddy 502 to remain unhealthy after one recovery attempt" >&2; exit 1; fi
grep -Fq "restart termai-public-bridge.service" "$FAKE_SYSTEMCTL_LOG"
grep -Fq "did not reach 2 consecutive successes after one controlled bridge restart" "$FAKE_LOG_FILE"

echo "public_gateway_monitor_spec: ok"
