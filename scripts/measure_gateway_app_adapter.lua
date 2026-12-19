-- Measures adapter-only RSS delta and in-process JSON dispatch CPU latency.
package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local json = require("json")
local function rss_kib()
  local file = io.open("/proc/self/status", "r")
  if not file then return nil end
  local data = file:read("*a")
  file:close()
  return tonumber(data:match("VmRSS:%s+(%d+)%s+kB"))
end
local function percentile(values, fraction)
  table.sort(values)
  return values[math.max(1, math.ceil(#values * fraction))]
end

-- Load TermAI/Gateway primitives before taking the baseline.
require("session")
require("models")
require("prompt")
require("tools")
require("agent.runtime.facade")
require("agent.gateway.http.request")
require("agent.gateway.http.response")
require("agent.gateway.http.auth")
require("agent.gateway.http.limits")
collectgarbage("collect")
local baseline_rss = rss_kib()
local baseline_heap = collectgarbage("count")

local app = require("agent.runtime.app_facade")
local adapter = require("agent.gateway.app_adapter")
collectgarbage("collect")
local loaded_rss = rss_kib()
local loaded_heap = collectgarbage("count")

local token = string.rep("a", 64)
local modules = {
  json = json, app = app,
  store = { authenticate = function(value) return value == token and { id = "bench" } or nil end },
}
local ctx, samples = {}, {}
for _ = 1, 1000 do
  local conn = {}
  function conn:send(data) return #data end
  local request = {
    method = "GET", path = "/health", body = "",
    headers = { authorization = "Bearer " .. token },
  }
  local started = os.clock()
  assert(adapter.dispatch(conn, request, modules, ctx, {}))
  samples[#samples + 1] = (os.clock() - started) * 1000
end

print(string.format("lua_version=%s", _VERSION))
print(string.format("rss_baseline_kib=%s", tostring(baseline_rss)))
print(string.format("rss_adapter_loaded_kib=%s", tostring(loaded_rss)))
print(string.format("rss_adapter_delta_kib=%s", tostring(loaded_rss and baseline_rss and loaded_rss - baseline_rss)))
print(string.format("lua_heap_delta_kib=%.2f", loaded_heap - baseline_heap))
print(string.format("health_dispatch_cpu_p50_ms=%.4f", percentile(samples, 0.50)))
print(string.format("health_dispatch_cpu_p95_ms=%.4f", percentile(samples, 0.95)))
print("requests=1000")
print("latency_scope=in-process adapter dispatch; excludes TCP, Copas scheduling and network")
