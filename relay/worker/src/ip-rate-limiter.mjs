const RATE_WINDOW_MS = 60 * 1000;
const IP_CONNECTION_LIMIT = 5;

async function hashIp(ip) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(ip));
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

export class IpRateLimiter {
  constructor(state) {
    this.state = state;
    // SQLite-backed Durable Object storage makes the counter durable across
    // hibernation/eviction. A single global object serializes all IP buckets.
    this.state.storage.sql.exec(
      "CREATE TABLE IF NOT EXISTS ip_rate_limits (ip_hash TEXT PRIMARY KEY, window_started_at INTEGER NOT NULL, request_count INTEGER NOT NULL)",
    );
    this.state.storage.sql.exec(
      "CREATE INDEX IF NOT EXISTS ip_rate_limits_window_idx ON ip_rate_limits(window_started_at)",
    );
  }

  async fetch(request) {
    if (request.method !== "POST") {
      return Response.json({ error: "method_not_allowed" }, { status: 405 });
    }

    const suppliedIp = request.headers.get("X-TermAI-Client-IP") || "unknown";
    const ip = suppliedIp.length <= 64 ? suppliedIp : "unknown";
    const ipHash = await hashIp(ip);
    const now = Date.now();

    // Keep the table bounded and avoid storing raw IP addresses.
    this.state.storage.sql.exec(
      "DELETE FROM ip_rate_limits WHERE window_started_at < ?",
      now - RATE_WINDOW_MS,
    );

    const cursor = this.state.storage.sql.exec(
      `INSERT INTO ip_rate_limits (ip_hash, window_started_at, request_count)
       VALUES (?, ?, 1)
       ON CONFLICT(ip_hash) DO UPDATE SET
         window_started_at = CASE
           WHEN ? - window_started_at >= ? THEN ?
           ELSE window_started_at
         END,
         request_count = CASE
           WHEN ? - window_started_at >= ? THEN 1
           WHEN request_count < ? THEN request_count + 1
           ELSE request_count
         END
       RETURNING request_count, window_started_at`,
      ipHash,
      now,
      now,
      RATE_WINDOW_MS,
      now,
      now,
      RATE_WINDOW_MS,
      IP_CONNECTION_LIMIT + 1,
    );
    const row = cursor.toArray()[0];
    if (!row) return Response.json({ error: "rate_limiter_unavailable" }, { status: 503 });

    if (row.request_count > IP_CONNECTION_LIMIT) {
      const retryAfter = Math.max(1, Math.ceil((row.window_started_at + RATE_WINDOW_MS - now) / 1000));
      return Response.json(
        { error: "rate_limited" },
        { status: 429, headers: { "Retry-After": String(retryAfter) } },
      );
    }

    return new Response(null, { status: 204 });
  }
}

export const ipRateLimits = Object.freeze({
  windowMs: RATE_WINDOW_MS,
  connectionLimit: IP_CONNECTION_LIMIT,
});
