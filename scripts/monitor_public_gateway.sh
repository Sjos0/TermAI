#!/usr/bin/env bash
set -uo pipefail

LOCAL_HEALTH_URL="${TERMAI_GATEWAY_HEALTH_URL:-http://127.0.0.1:8765/health}"
LOCAL_AUTH_URL="${TERMAI_GATEWAY_AUTH_URL:-http://127.0.0.1:8765/api/v1/capabilities}"
PUBLIC_HOST="${TERMAI_PUBLIC_HOST:-fluffy-panda-9cb1e5c3795e.sg.viaduct.sh}"
PUBLIC_HEALTH_URL="https://${PUBLIC_HOST}/health"
PUBLIC_AUTH_URL="https://${PUBLIC_HOST}/api/v1/capabilities"
CURL_BIN="${CURL_BIN:-curl}"
SYSTEMCTL_BIN="${SYSTEMCTL_BIN:-systemctl}"
LOGGER_BIN="${LOGGER_BIN:-logger}"
RETRIES="${TERMAI_PUBLIC_PROBE_RETRIES:-5}"
RETRY_DELAY="${TERMAI_PUBLIC_PROBE_DELAY:-2}"
RECOVERY_RETRIES="${TERMAI_PUBLIC_RECOVERY_RETRIES:-15}"
RECOVERY_DELAY="${TERMAI_PUBLIC_RECOVERY_DELAY:-1}"
STATE_DIR="${TERMAI_MONITOR_STATE_DIR:-/var/lib/termai-public-bridge-monitor}"
TAG="termai-public-gateway-monitor"
LAST_STATUS=""
LAST_HEADERS=""

log() {
  "$LOGGER_BIN" -t "$TAG" -- "$1" 2>/dev/null || true
}

tmp_dir="$(mktemp -d)" || {
  log "unhealthy: unable to create temporary probe directory"
  exit 1
}
trap 'rm -rf "$tmp_dir"' EXIT

probe_endpoint() {
  local url="$1"
  local prefix="$2"
  local authenticated="$3"
  local status

  LAST_HEADERS="$tmp_dir/${prefix}.headers"
  if [[ "$authenticated" == "yes" ]]; then
    status="$("$CURL_BIN" --silent --show-error --connect-timeout 5 --max-time 12 \
      --header 'Authorization: Bearer invalid-public-monitor-token' \
      --dump-header "$LAST_HEADERS" --output "$tmp_dir/${prefix}.body" \
      --write-out '%{http_code}' "$url" 2>/dev/null)" || {
        LAST_STATUS=""
        return 1
      }
  else
    status="$("$CURL_BIN" --silent --show-error --connect-timeout 5 --max-time 12 \
      --dump-header "$LAST_HEADERS" --output "$tmp_dir/${prefix}.body" \
      --write-out '%{http_code}' "$url" 2>/dev/null)" || {
        LAST_STATUS=""
        return 1
      }
  fi
  LAST_STATUS="$status"

  [[ "$status" == "401" ]] || return 1
  grep -Fqi 'WWW-Authenticate: Bearer realm="TermAI Gateway"' "$LAST_HEADERS" || return 1
  grep -Eq '"code"[[:space:]]*:[[:space:]]*"invalid_token"' "$tmp_dir/${prefix}.body" || return 1
  if grep -Eiq '^(server:[[:space:]]*waitress|x-dance-release:)' "$LAST_HEADERS"; then
    return 1
  fi
  return 0
}

probe_gateway_set() {
  local scope="$1"
  local health_url="$2"
  local auth_url="$3"

  probe_endpoint "$health_url" "${scope}-health" no || return 1
  probe_endpoint "$auth_url" "${scope}-auth" yes || return 1
  return 0
}

if ! "$SYSTEMCTL_BIN" is-active --quiet termai-gateway.service; then
  log "unhealthy: Gateway systemd unit is inactive"
  exit 1
fi

if ! probe_gateway_set local "$LOCAL_HEALTH_URL" "$LOCAL_AUTH_URL"; then
  log "unhealthy: loopback health/auth endpoints did not identify as TermAI Gateway"
  exit 1
fi

bridge_started=0
if ! "$SYSTEMCTL_BIN" is-active --quiet termai-public-bridge.service; then
  if ! "$SYSTEMCTL_BIN" start termai-public-bridge.service; then
    log "recovery failed: unable to start public bridge"
    exit 1
  fi
  bridge_started=1
fi

attempt=1
while [[ "$attempt" -le "$RETRIES" ]]; do
  if probe_gateway_set public "$PUBLIC_HEALTH_URL" "$PUBLIC_AUTH_URL"; then
    log "healthy: public HTTPS health and authenticated route reach TermAI Gateway"
    exit 0
  fi
  attempt=$((attempt + 1))
  if [[ "$attempt" -le "$RETRIES" ]]; then
    sleep "$RETRY_DELAY"
  fi
done

# A Caddy 404/502 means the public edge has lost the pinned route or cannot
# reach the tunnel. Restart once per cooldown window; never restart for a
# different upstream (e.g. the unrelated portal/Waitress response).
if [[ "$bridge_started" -eq 0 ]] && \
   [[ "$LAST_STATUS" == "404" || "$LAST_STATUS" == "502" ]] && \
   grep -Eiq '^(server:[[:space:]]*Caddy|via:[[:space:]]*1\.1[[:space:]]*Caddy)' "$LAST_HEADERS"; then
  edge_status="$LAST_STATUS"
  mkdir -p "$STATE_DIR" || {
    log "recovery failed: unable to access monitor state directory"
    exit 1
  }
  last_restart_file="$STATE_DIR/last-bridge-restart"
  now="$(date +%s)"
  last_restart=0
  if [[ -r "$last_restart_file" ]]; then
    read -r last_restart < "$last_restart_file" || last_restart=0
  fi
  if [[ "$last_restart" =~ ^[0-9]+$ ]] && (( now - last_restart < 300 )); then
    log "unhealthy: public edge returned Caddy $edge_status; bridge restart cooldown active"
    exit 1
  fi
  printf '%s\n' "$now" > "$last_restart_file" || {
    log "recovery failed: unable to record bridge restart cooldown"
    exit 1
  }
  if ! "$SYSTEMCTL_BIN" restart termai-public-bridge.service; then
    log "recovery failed: bridge restart after Caddy $edge_status did not complete"
    exit 1
  fi
  attempt=1
  while [[ "$attempt" -le "$RECOVERY_RETRIES" ]]; do
    if probe_gateway_set public "$PUBLIC_HEALTH_URL" "$PUBLIC_AUTH_URL"; then
      log "recovered: public Gateway health/auth restored after controlled bridge restart"
      exit 0
    fi
    attempt=$((attempt + 1))
    if [[ "$attempt" -le "$RECOVERY_RETRIES" ]]; then
      sleep "$RECOVERY_DELAY"
    fi
  done
  log "unhealthy: public health/auth still fail after one controlled bridge restart"
  exit 1
fi

if [[ "$bridge_started" -eq 1 ]]; then
  log "unhealthy: bridge was started but public Gateway health/auth did not become ready"
else
  log "unhealthy: public endpoint identity mismatch; no blind restart attempted"
fi
exit 1
