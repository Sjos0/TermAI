-- Operações de credenciais: somente hashes persistidos, token bruto entregue uma vez.
local crypto = require("agent.gateway.crypto")
local state = require("agent.gateway.store.state")
local persistence = require("agent.gateway.store.persistence")
local M = {}
local DEFAULT_SCOPES = { "sessions:read", "messages:write", "events:read", "approvals:decide" }
local OPTIONAL_SCOPES = { "models:write" }

local function ready()
  if state.loaded then return true end
  return persistence.load()
end
local function public_record(record)
  local scopes = {}
  for _, scope in ipairs(record.scopes or {}) do scopes[#scopes + 1] = scope end
  return { id = record.id, name = record.name, scopes = scopes,
    createdAt = record.createdAt, revokedAt = record.revokedAt, tokenVersion = record.tokenVersion }
end
local function valid_scopes(scopes)
  local allowed, result = {}, {}
  for _, scope in ipairs(DEFAULT_SCOPES) do allowed[scope] = true end
  for _, scope in ipairs(OPTIONAL_SCOPES) do allowed[scope] = true end
  if scopes ~= nil and type(scopes) ~= "table" then return nil end
  local seen = {}
  for _, scope in ipairs(scopes or DEFAULT_SCOPES) do
    if not allowed[scope] then return nil end
    if not seen[scope] then result[#result + 1] = scope; seen[scope] = true end
  end
  if #result == 0 then return nil end
  return result
end

-- Issue a 256-bit bearer token and persist only its SHA-256 digest.
function M.issue(name, scopes)
  local ok, err = ready(); if not ok then return nil, err end
  local safe_scopes = valid_scopes(scopes)
  if not safe_scopes then return nil, { code = "invalid_device_scope" } end
  local id, token = crypto.random_token(12), crypto.random_token(32)
  if not id or not token then return nil, { code = "secure_random_failed" } end
  local digest, hash_error = crypto.sha256(token)
  if not digest then return nil, { code = hash_error } end
  local device_name = tostring(name or "Android device"):gsub("[%c]", " "):sub(1, 80)
  local record = { id = id, name = device_name,
    tokenHash = digest, scopes = safe_scopes, createdAt = os.time(), tokenVersion = 1 }
  state.devices[id] = record
  local saved, save_error = persistence.save()
  if not saved then state.devices[id] = nil; return nil, save_error end
  return token, public_record(record)
end

-- Authenticate a bearer token and optionally enforce a capability scope.
function M.authenticate(token, required_scope)
  local ok, err = ready(); if not ok then return nil, err end
  if type(token) ~= "string" or #token ~= 64 or not token:match("^[0-9a-f]+$") then return nil end
  local digest = crypto.sha256(token)
  if not digest then return nil, { code = "sha256_unavailable" } end
  for _, record in pairs(state.devices) do
    if not record.revokedAt and record.tokenHash
      and crypto.constant_time_equals(record.tokenHash, digest) then
      if required_scope then
        local found = false
        for _, scope in ipairs(record.scopes or {}) do if scope == required_scope then found = true end end
        if not found then return nil, { code = "insufficient_scope" } end
      end
      return public_record(record)
    end
  end
  return nil
end

-- Rotate a token atomically; the previous bearer stops working immediately.
function M.rotate(token)
  local record, auth_error = M.authenticate(token)
  if not record then return nil, auth_error or { code = "invalid_token" } end
  local stored = state.devices[record.id]
  local next_token = crypto.random_token(32)
  if not next_token then return nil, { code = "secure_random_failed" } end
  local digest = crypto.sha256(next_token)
  if not digest then return nil, { code = "sha256_unavailable" } end
  local previous_hash, previous_version, previous_rotated = stored.tokenHash, stored.tokenVersion, stored.rotatedAt
  stored.tokenHash, stored.tokenVersion, stored.rotatedAt = digest, previous_version + 1, os.time()
  local saved, save_error = persistence.save()
  if not saved then
    stored.tokenHash, stored.tokenVersion, stored.rotatedAt = previous_hash, previous_version, previous_rotated
    return nil, save_error
  end
  return next_token, public_record(stored)
end

-- Revoke a paired device and persist the revocation before returning success.
function M.revoke(device_id)
  local ok, err = ready(); if not ok then return nil, err end
  local record = state.devices[device_id]
  if not record or record.revokedAt then return nil, { code = "device_not_found" } end
  local previous_hash = record.tokenHash
  record.tokenHash, record.revokedAt = nil, os.time()
  local saved, save_error = persistence.save()
  if not saved then record.tokenHash, record.revokedAt = previous_hash, nil; return nil, save_error end
  return true
end

-- List paired devices without ever returning credential hashes.
function M.list_devices()
  local ok, err = ready(); if not ok then return nil, err end
  local result = {}
  for _, record in pairs(state.devices) do result[#result + 1] = public_record(record) end
  table.sort(result, function(left, right) return left.createdAt < right.createdAt end)
  return result
end

return M
