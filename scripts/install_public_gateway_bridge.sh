#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "Run this installer as root (for example: sudo $0)." >&2
  exit 1
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
unit_dir="/etc/systemd/system"
monitor_path="/usr/local/libexec/termai-public-bridge-monitor.sh"

if ! systemctl is-active --quiet termai-gateway.service; then
  echo "termai-gateway.service must already be active; this installer will not start a second Gateway." >&2
  exit 1
fi

if [[ -f "$unit_dir/termai-public-bridge.service" && ! -e "$unit_dir/termai-public-bridge.service.pre-399" ]]; then
  cp -a "$unit_dir/termai-public-bridge.service" "$unit_dir/termai-public-bridge.service.pre-399"
fi

install -D -m 0755 "$repo_root/scripts/monitor_public_gateway.sh" "$monitor_path"
install -D -m 0644 "$repo_root/deploy/systemd/termai-public-bridge.service" \
  "$unit_dir/termai-public-bridge.service"
install -D -m 0644 "$repo_root/deploy/systemd/termai-public-bridge-monitor.service" \
  "$unit_dir/termai-public-bridge-monitor.service"
install -D -m 0644 "$repo_root/deploy/systemd/termai-public-bridge-monitor.timer" \
  "$unit_dir/termai-public-bridge-monitor.timer"

systemctl daemon-reload
systemctl enable termai-public-bridge.service
systemctl restart termai-public-bridge.service
systemctl enable --now termai-public-bridge-monitor.timer
systemctl start termai-public-bridge-monitor.service
systemctl --no-pager --full status termai-public-bridge.service termai-public-bridge-monitor.timer
