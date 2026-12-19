package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

local pairing_limit = require("agent.gateway.http.pairing_limit")
local secret = string.rep("a", 64)

local function conn(peer)
  return { getpeername = function() return peer end }
end

local function request(ip, proxy_secret)
  local headers = { ["x-real-ip"] = ip }
  if proxy_secret then headers["x-termai-proxy-auth"] = proxy_secret end
  return { headers = headers }
end

local function allow(state, peer, ip, proxy_secret, configured_secret)
  return pairing_limit.allow(conn(peer), state, request(ip, proxy_secret), configured_secret)
end

local trusted_state = {}
for _ = 1, 5 do
  assert(allow(trusted_state, "127.0.0.1", "198.51.100.10", secret, secret),
    "trusted proxy client may use its five attempts")
end
assert(not allow(trusted_state, "127.0.0.1", "198.51.100.10", secret, secret),
  "trusted proxy client is limited after five attempts")
assert(allow(trusted_state, "127.0.0.1", "198.51.100.11", secret, secret),
  "trusted proxy clients have independent per-IP limits")

local untrusted_state = {}
for _ = 1, 5 do
  assert(allow(untrusted_state, "127.0.0.1", "203.0.113.10", nil, secret),
    "forwarded headers without the proxy secret are ignored")
end
assert(not allow(untrusted_state, "127.0.0.1", "203.0.113.11", nil, secret),
  "untrusted forwarded IP cannot bypass the loopback peer limit")

local direct_state = {}
for _ = 1, 5 do
  assert(allow(direct_state, "192.0.2.10", "198.51.100.10", secret, secret),
    "non-loopback peers remain identified by their socket address")
end
assert(not allow(direct_state, "192.0.2.10", "198.51.100.11", secret, secret),
  "forwarded headers are never trusted from non-loopback peers")

local malformed_state = {}
for _ = 1, 5 do
  assert(allow(malformed_state, "127.0.0.1", "not-an-ip", secret, secret),
    "malformed forwarded addresses fall back to the socket peer")
end
assert(not allow(malformed_state, "127.0.0.1", "not-an-ip", secret, secret),
  "malformed forwarded addresses cannot create new rate-limit identities")

local global_state = {}
for index = 1, 30 do
  local ip = "198.51.100." .. tostring(index)
  assert(allow(global_state, "127.0.0.1", ip, secret, secret),
    "global limit allows the first thirty pairing attempts")
end
assert(not allow(global_state, "127.0.0.1", "198.51.100.31", secret, secret),
  "global pairing limit remains enforced across proxy clients")

print("gateway_pairing_limit_spec: OK")
