-- In-memory, short-lived, one-time pairing codes issued by the local operator.
local crypto = require("agent.gateway.crypto")
local store = require("agent.gateway.store")
local M = {}
local pending = {}
local MAX_PENDING = 8
local DEFAULT_TTL = 300

function M.create(device_name, scopes, ttl)
  local count = 0
  for code, entry in pairs(pending) do
    if entry.expiresAt <= os.time() then pending[code] = nil
    else count = count + 1 end
  end
  if count >= MAX_PENDING then return nil, { code = "pairing_capacity" } end

  for _ = 1, 8 do
    local code, err = crypto.pairing_code()
    if not code then return nil, { code = err or "secure_random_failed" } end
    if not pending[code] then
      local now = os.time()
      pending[code] = {
        deviceName = tostring(device_name or "Android device"):gsub("[%c]", " "):sub(1, 80),
        scopes = scopes, createdAt = now, expiresAt = now + (tonumber(ttl) or DEFAULT_TTL),
      }
      return code, pending[code].expiresAt
    end
  end
  return nil, { code = "pairing_code_collision" }
end

-- A successful exchange consumes the code and returns the bearer token once.
function M.exchange(code)
  if type(code) ~= "string" or not code:match("^%d%d%d%d%d%d$") then
    return nil, { code = "invalid_pairing_code" }
  end
  local entry = pending[code]
  if not entry or entry.expiresAt <= os.time() then
    pending[code] = nil
    return nil, { code = "invalid_or_expired_pairing_code" }
  end
  local token, device = store.issue(entry.deviceName, entry.scopes)
  if not token then return nil, device end
  pending[code] = nil
  return token, device
end

function M.expire_all()
  pending = {}
end

function M.pending_count()
  local count = 0
  for _ in pairs(pending) do count = count + 1 end
  return count
end

return M
