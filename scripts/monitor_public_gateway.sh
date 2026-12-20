#!/usr/bin/env bash
set -uo pipefail

LOCAL_HEALTH_URL="${TERMAI_GATEWAY_HEALTH_URL:-http://127.0.0.1:8765/health}"
LOCAL_AUTH_URL="${TERMAI_GATEWAY_AUTH_URL:-http://127.0.0.1:8765/api/v1/capabilities}"
PUBLIC_HOST="${TERMAI_PUBLIC_HOST:-termai-gateway-sjos0-live.sg.viaduct.sh}"
PUBLIC_HEALTH_URL="https://${PUBLIC_HOST}/health"
PUBLIC_AUTH_URL="https://${PUBLIC_HOST}/api/v1/capabilities"
PUBLIC_PAIR_URL="https://${PUBLIC_HOST}/api/v1/pair"
CURL_BIN="${CURL_BIN:-curl}"
SYSTEMCTL_BIN="${SYSTEMCTL_BIN:-systemctl}"
LOGGER_BIN="${LOGGER_BIN:-logger}"
RETRIES="${TERMAI_PUBLIC_PROBE_RETRIES:-5}"
RETRY_DELAY="${TERMAI_PUBLIC_PROBE_DELAY:-2}"
RECOVERY_RETRIES="${TERMAI_PUBLIC_RECOVERY_RETRIES:-15}"
RECOVERY_DELAY="${TERMAI_PUBLIC_RECOVERY_DELAY:-1}"
RESTART_COOLDOWN="${TERMAI_PUBLIC_RESTART_COOLDOWN:-300}"
RECOVERY_STARTUP_GRACE="${TERMAI_PUBLIC_RECOVERY_STARTUP_GRACE:-15}"
VIADUCT_BIN="${TERMAI_VIADUCT_BIN:-viaduct}"
PUBLIC_TUNNEL_NAME="${TERMAI_PUBLIC_TUNNEL_NAME:-termai-gateway-sjos0-live}"
VIADUCT_USER="${TERMAI_VIADUCT_USER:-ubuntu}"
RUNUSER_BIN="${TERMAI_RUNUSER_BIN:-/usr/sbin/runuser}"
STATE_DIR="${TERMAI_MONITOR_STATE_DIR:-/var/lib/termai-public-bridge-monitor}"
TAG="termai-public-gateway-monitor"
LAST_STATUS=""
LAST_HEADERS=""
LAST_TRANSPORT_FAILURE=0
EDGE_FAILURE_REASON=""
UPSTREAM_MISMATCH_SEEN=0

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
  LAST_TRANSPORT_FAILURE=0
  if [[ "$authenticated" == "yes" ]]; then
    status="$("$CURL_BIN" --silent --show-error --connect-timeout 5 --max-time 12 \
      --header 'Authorization: Bearer invalid-public-monitor-token' \
      --dump-header "$LAST_HEADERS" --output "$tmp_dir/${prefix}.body" \
      --write-out '%{http_code}' "$url" 2>/dev/null)" || {
        LAST_STATUS="000"
        LAST_TRANSPORT_FAILURE=1
        return 1
      }
  else
    status="$("$CURL_BIN" --silent --show-error --connect-timeout 5 --max-time 12 \
      --dump-header "$LAST_HEADERS" --output "$tmp_dir/${prefix}.body" \
      --write-out '%{http_code}' "$url" 2>/dev/null)" || {
        LAST_STATUS="000"
        LAST_TRANSPORT_FAILURE=1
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

probe_pairing_endpoint() {
  local url="$1"
  local prefix="$2"
  local status

  LAST_HEADERS="$tmp_dir/${prefix}.headers"
  LAST_TRANSPORT_FAILURE=0
  status="$("$CURL_BIN" --silent --show-error --connect-timeout 5 --max-time 12 \
    --request POST --header 'Content-Type: application/json' \
    --data-binary '{"code":"00000"}' \
    --dump-header "$LAST_HEADERS" --output "$tmp_dir/${prefix}.body" \
    --write-out '%{http_code}' "$url" 2>/dev/null)" || {
      LAST_STATUS="000"
      LAST_TRANSPORT_FAILURE=1
      return 1
    }
  LAST_STATUS="$status"

  if [[ "$status" == "429" ]] && \
     grep -Eq '"code"[[:space:]]*:[[:space:]]*"pairing_rate_limited"' "$tmp_dir/${prefix}.body"; then
    return 0
  fi
  [[ "$status" == "400" || "$status" == "401" ]] || return 1
  grep -Eq '"code"[[:space:]]*:[[:space:]]*"(invalid_pairing_code|invalid_pairing_code_format)"' \
    "$tmp_dir/${prefix}.body" || return 1
  return 0
}

tunnel_is_active() {
  local output
  if [[ "$VIADUCT_BIN" == */* ]]; then
    if [[ ! -x "$VIADUCT_BIN" ]]; then
      log "Viaduct status unavailable: binary is not executable at configured path"
      return 1
    fi
  else
    if ! command -v "$VIADUCT_BIN" >/dev/null 2>&1; then
      log "Viaduct status unavailable: binary not found on PATH"
      return 1
    fi
  fi
  if [[ "$EUID" -eq 0 ]]; then
    [[ -x "$RUNUSER_BIN" ]] || {
      log "Viaduct status unavailable: runuser binary missing"
      return 1
    }
    output="$(timeout 15 "$RUNUSER_BIN" -u "$VIADUCT_USER" -- env \
      HOME="/home/$VIADUCT_USER" \
      PATH="/home/$VIADUCT_USER/.local/bin:/usr/local/bin:/usr/bin:/bin" \
      "$VIADUCT_BIN" list 2>/dev/null)" || {
        log "Viaduct status unavailable: list command timed out or failed"
        return 1
      }
  else
    output="$(timeout 15 "$VIADUCT_BIN" list 2>/dev/null)" || {
      log "Viaduct status unavailable: list command timed out or failed"
      return 1
    }
  fi
  if grep -Fq "$PUBLIC_TUNNEL_NAME" <<<"$output"; then
    log "Viaduct tunnel $PUBLIC_TUNNEL_NAME is active"
    return 0
  fi
  log "Viaduct list did not report $PUBLIC_TUNNEL_NAME as active"
  return 1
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
    if [[ -z "$EDGE_FAILURE_REASON" ]]; then
      if probe_pairing_endpoint "$PUBLIC_PAIR_URL" public-pairing; then
        log "healthy: public HTTPS health, authenticated and pairing routes reach TermAI Gateway"
        exit 0
      fi
      if [[ "$LAST_TRANSPORT_FAILURE" -eq 1 ]]; then
        EDGE_FAILURE_REASON="public pairing transport failure (curl status 000)"
      elif [[ "$LAST_STATUS" == "404" || "$LAST_STATUS" == "502" ]] && \
           grep -Eiq '^(server:[[:space:]]*Caddy|via:[[:space:]]*1\.1[[:space:]]*Caddy)' "$LAST_HEADERS"; then
        EDGE_FAILURE_REASON="Caddy $LAST_STATUS on pairing route"
      else
        UPSTREAM_MISMATCH_SEEN=1
      fi
      break
    fi
  else
    if [[ "$LAST_TRANSPORT_FAILURE" -eq 1 ]]; then
      EDGE_FAILURE_REASON="public transport failure (curl status 000)"
    elif [[ "$LAST_STATUS" == "404" || "$LAST_STATUS" == "502" ]] && \
         grep -Eiq '^(server:[[:space:]]*Caddy|via:[[:space:]]*1\.1[[:space:]]*Caddy)' "$LAST_HEADERS"; then
      EDGE_FAILURE_REASON="Caddy $LAST_STATUS"
    else
      UPSTREAM_MISMATCH_SEEN=1
    fi
  fi
  attempt=$((attempt + 1))
  if [[ "$attempt" -le "$RETRIES" ]]; then
    sleep "$RETRY_DELAY"
  fi
done

# Remember transient edge failures across the whole probe window. A later 401
# must not erase an earlier Caddy 404/502 or curl transport failure: otherwise
# the monitor reports healthy and never repairs the tunnel that just dropped.
# Never restart when a non-Gateway upstream/identity mismatch was observed.
if [[ "$bridge_started" -eq 0 ]] && \
   [[ -n "$EDGE_FAILURE_REASON" ]] && \
   [[ "$UPSTREAM_MISMATCH_SEEN" -eq 0 ]]; then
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
  if tunnel_is_active; then
    log "unhealthy: public edge failure ($EDGE_FAILURE_REASON); named Viaduct tunnel $PUBLIC_TUNNEL_NAME is still active, suppressing restart"
    exit 1
  fi
  if [[ ! "$RESTART_COOLDOWN" =~ ^[0-9]+$ ]]; then
    RESTART_COOLDOWN=300
  fi
  if [[ "$last_restart" =~ ^[0-9]+$ ]] && (( now - last_restart < RESTART_COOLDOWN )); then
    log "unhealthy: public edge failure ($EDGE_FAILURE_REASON); bridge restart cooldown active"
    exit 1
  fi
  printf '%s\n' "$now" > "$last_restart_file" || {
    log "recovery failed: unable to record bridge restart cooldown"
    exit 1
  }
  if ! "$SYSTEMCTL_BIN" restart termai-public-bridge.service; then
    log "recovery failed: bridge restart after $EDGE_FAILURE_REASON did not complete"
    exit 1
  fi
  if [[ "$RECOVERY_STARTUP_GRACE" =~ ^[0-9]+$ ]] && (( RECOVERY_STARTUP_GRACE > 0 )); then
    sleep "$RECOVERY_STARTUP_GRACE"
  fi
  attempt=1
  recovery_successes=0
  recovery_confirmations="${TERMAI_PUBLIC_RECOVERY_CONFIRMATIONS:-3}"
  while [[ "$attempt" -le "$RECOVERY_RETRIES" ]]; do
    if probe_gateway_set public "$PUBLIC_HEALTH_URL" "$PUBLIC_AUTH_URL"; then
      recovery_successes=$((recovery_successes + 1))
      if [[ "$recovery_successes" -ge "$recovery_confirmations" ]]; then
        if probe_pairing_endpoint "$PUBLIC_PAIR_URL" public-pairing-recovery; then
          log "recovered: public Gateway health/auth/pairing routes restored after controlled bridge restart"
          exit 0
        fi
        if [[ "$LAST_TRANSPORT_FAILURE" -eq 1 ]]; then
          log "unhealthy: public pairing transport still failed after controlled bridge restart"
        else
          log "unhealthy: public pairing route did not identify as TermAI Gateway after controlled bridge restart"
        fi
        exit 1
      fi
    else
      recovery_successes=0
    fi
    attempt=$((attempt + 1))
    if [[ "$attempt" -le "$RECOVERY_RETRIES" ]]; then
      sleep "$RECOVERY_DELAY"
    fi
  done
  log "unhealthy: public health/auth did not reach $recovery_confirmations consecutive successes after one controlled bridge restart"
  exit 1
fi

if [[ "$bridge_started" -eq 1 ]]; then
  log "unhealthy: bridge was started but public Gateway health/auth did not become ready"
else
  log "unhealthy: public endpoint identity mismatch or unclassified failure; no blind restart attempted"
fi
exit 1
