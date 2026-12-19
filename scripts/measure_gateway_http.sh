#!/usr/bin/env bash
set -euo pipefail
TOKEN="\${TOKEN:-}"
if [ -z "$TOKEN" ]; then echo "Set TOKEN to a paired Gateway device token" >&2; exit 2; fi
BASE_URL="\${BASE_URL:-http://127.0.0.1:8765}"
samples="$(mktemp)"
trap 'rm -f "$samples"' EXIT
for _ in $(seq 1 100); do
  curl -fsS -o /dev/null -w '%{time_total}\n' \
    -H "Authorization: Bearer $TOKEN" "$BASE_URL/health" >> "$samples"
done
sort -n "$samples" | awk '
  { samples[NR] = $1 * 1000 }
  END {
    p50 = int((NR + 1) * 0.50)
    p95 = int((NR + 1) * 0.95)
    if (p50 < 1) p50 = 1
    if (p95 < 1) p95 = 1
    printf "gateway_http_health_samples=%d\n", NR
    printf "gateway_http_health_p50_ms=%.3f\n", samples[p50]
    printf "gateway_http_health_p95_ms=%.3f\n", samples[p95]
  }'
