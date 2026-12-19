import test from "node:test";
import assert from "node:assert/strict";
import worker, { IpRateLimiter, ipRateLimits } from "../src/index.mjs";

class FakeSql {
  rows = new Map();

  exec(query, ...bindings) {
    if (query.startsWith("CREATE ")) return { toArray: () => [] };
    if (query.startsWith("DELETE FROM ip_rate_limits")) {
      const cutoff = bindings[0];
      for (const [key, row] of this.rows) {
        if (row.window_started_at < cutoff) this.rows.delete(key);
      }
      return { toArray: () => [] };
    }
    assert.match(query, /INSERT INTO ip_rate_limits/);
    const [ipHash, now, resetNow, windowMs, windowStart, checkNow, checkWindow, cap] = bindings;
    let row = this.rows.get(ipHash);
    if (!row) {
      row = { window_started_at: now, request_count: 1 };
    } else if (resetNow - row.window_started_at >= windowMs) {
      row = { window_started_at: windowStart, request_count: 1 };
    } else if (row.request_count < cap) {
      row = { ...row, request_count: row.request_count + 1 };
    }
    this.rows.set(ipHash, row);
    return { toArray: () => [{ ...row }] };
  }
}

function createLimiter() {
  const sql = new FakeSql();
  const limiter = new IpRateLimiter({ storage: { sql } });
  return { limiter, sql };
}

test("global IP limiter rejects a single IP across different gateway_id values before dispatch", async () => {
  const { limiter } = createLimiter();
  const dispatches = [];
  const env = {
    IP_RATE_LIMITER: {
      idFromName(name) {
        assert.equal(name, "global");
        return name;
      },
      get(id) {
        assert.equal(id, "global");
        return { fetch: (request) => limiter.fetch(request) };
      },
    },
    RELAY_HUB: {
      idFromName(gatewayId) {
        return gatewayId;
      },
      get(id) {
        return {
          fetch() {
            dispatches.push(id);
            return new Response("dispatched");
          },
        };
      },
    },
  };

  for (let index = 0; index < ipRateLimits.connectionLimit; index += 1) {
    const response = await worker.fetch(new Request(
      `https://relay.example/v1/connect?gateway_id=gateway_${index}`,
      { headers: { Upgrade: "websocket", "CF-Connecting-IP": "198.51.100.25" } },
    ), env);
    assert.equal(response.status, 200);
  }

  const blocked = await worker.fetch(new Request(
    "https://relay.example/v1/connect?gateway_id=gateway_alternate",
    { headers: { Upgrade: "websocket", "CF-Connecting-IP": "198.51.100.25" } },
  ), env);

  assert.equal(blocked.status, 429);
  assert.equal(blocked.headers.get("Retry-After") !== null, true);
  assert.equal(dispatches.length, ipRateLimits.connectionLimit);
  assert.deepEqual(dispatches, ["gateway_0", "gateway_1", "gateway_2", "gateway_3", "gateway_4"]);
});

test("global IP limiter keeps separate IP buckets and resets an expired window", async () => {
  const { limiter, sql } = createLimiter();
  const originalNow = Date.now;
  let now = 1_800_000_000_000;
  Date.now = () => now;
  try {
    const request = (ip) => new Request("https://ip-rate-limit.internal/check", {
      method: "POST",
      headers: { "X-TermAI-Client-IP": ip },
    });
    for (let index = 0; index < ipRateLimits.connectionLimit; index += 1) {
      assert.equal((await limiter.fetch(request("203.0.113.10"))).status, 204);
    }
    assert.equal((await limiter.fetch(request("203.0.113.10"))).status, 429);
    assert.equal((await limiter.fetch(request("203.0.113.11"))).status, 204);

    now += ipRateLimits.windowMs;
    assert.equal((await limiter.fetch(request("203.0.113.10"))).status, 204);
    assert.equal(sql.rows.size, 2);
    assert.equal([...sql.rows.keys()].every((key) => key.length === 64), true);
    assert.equal([...sql.rows.keys()].includes("203.0.113.10"), false);
  } finally {
    Date.now = originalNow;
  }
});

test("global IP limiter fails closed when Cloudflare IP metadata is absent", async () => {
  const { limiter } = createLimiter();
  for (let index = 0; index < ipRateLimits.connectionLimit; index += 1) {
    assert.equal((await limiter.fetch(new Request("https://ip-rate-limit.internal/check", {
      method: "POST",
    }))).status, 204);
  }
  assert.equal((await limiter.fetch(new Request("https://ip-rate-limit.internal/check", {
    method: "POST",
  }))).status, 429);
});
