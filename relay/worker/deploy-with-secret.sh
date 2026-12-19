#!/usr/bin/env bash
set -euo pipefail
: "${CLOUDFLARE_API_TOKEN:?Set CLOUDFLARE_API_TOKEN for the target Cloudflare account}"
: "${CLOUDFLARE_ACCOUNT_ID:?Set CLOUDFLARE_ACCOUNT_ID for the target Cloudflare account}"
: "${RELAY_CONNECTOR_TOKEN:?Set a random 32+ character RELAY_CONNECTOR_TOKEN shared with the VPS connector}"
cd "$(dirname "$0")"
printf '%s' "$RELAY_CONNECTOR_TOKEN" | npx wrangler secret put RELAY_CONNECTOR_TOKEN --account-id "$CLOUDFLARE_ACCOUNT_ID"
npx wrangler deploy --account-id "$CLOUDFLARE_ACCOUNT_ID"
