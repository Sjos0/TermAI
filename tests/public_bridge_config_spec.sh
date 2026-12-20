#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
bridge_unit="$repo_root/deploy/systemd/termai-public-bridge.service"
monitor_unit="$repo_root/deploy/systemd/termai-public-bridge-monitor.service"
monitor_script="$repo_root/scripts/monitor_public_gateway.sh"
workflow="$repo_root/.github/workflows/public-gateway-smoke.yml"
host="termai-gateway-sjos0-live.sg.viaduct.sh"

grep -Fq -- "--name termai-gateway-sjos0-live --region sg" "$bridge_unit"
if grep -Fq -- "--pin" "$bridge_unit"; then
  echo "service must use a restart-stable named subdomain, not transient --pin" >&2
  exit 1
fi
grep -Fq "Environment=TERMAI_PUBLIC_HOST=$host" "$monitor_unit"
grep -Fq 'PUBLIC_HOST="${TERMAI_PUBLIC_HOST:-termai-gateway-sjos0-live.sg.viaduct.sh}"' "$monitor_script"
grep -Fq "$host" "$workflow"

echo "public_bridge_config_spec: ok"
