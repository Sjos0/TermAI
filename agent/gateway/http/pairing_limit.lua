local M = {}
local crypto = require("agent.gateway.crypto")

local function peer_address(conn, request, trusted_proxy_secret)
  local ok, address = pcall(function() return conn:getpeername() end)
  local peer = ok and type(address) == "string" and address or "unknown"
  if peer ~= "127.0.0.1" and peer ~= "::1" then return peer end
  if type(trusted_proxy_secret) ~= "string" or #trusted_proxy_secret ~= 64 then return peer end

  local headers = request and request.headers
  if type(headers) ~= "table"
    or not crypto.constant_time_equals(headers["x-termai-proxy-auth"], trusted_proxy_secret) then
    return peer
  end

  local forwarded = headers["x-real-ip"]
  if type(forwarded) ~= "string" or #forwarded > 45
    or not forwarded:match("^[%x%.:]+$") or not forwarded:match("[%.:]") then
    return peer
  end
  return forwarded
end

function M.allow(conn, state, request, trusted_proxy_secret)
  local peer = peer_address(conn, request, trusted_proxy_secret)
  local now = os.time()
  state.pairing_attempts = state.pairing_attempts or {}
  local count = 0
  for key, item in pairs(state.pairing_attempts) do
    if now - item.startedAt >= 60 then state.pairing_attempts[key] = nil
    else count = count + 1 end
  end
  local global = state.pairing_global
  if not global or now - global.startedAt >= 60 then
    global = { startedAt = now, count = 0 }
    state.pairing_global = global
  end
  global.count = global.count + 1
  if global.count > 30 then return false end

  local entry = state.pairing_attempts[peer]
  if not entry then
    if count >= 128 then return false end
    entry = { startedAt = now, count = 0 }
    state.pairing_attempts[peer] = entry
  elseif now - entry.startedAt >= 60 then
    entry.startedAt, entry.count = now, 0
  end
  entry.count = entry.count + 1
  return entry.count <= 5
end

return M
