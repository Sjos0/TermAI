-- Primitivas criptográficas do Gateway: OpenSSL CSPRNG, SHA-256 e comparação constante.
local M = {}
local function hex(value)
  return (value:gsub(".", function(char) return string.format("%02x", char:byte()) end))
end

-- Generate cryptographically secure random bytes using OpenSSL RAND_bytes.
function M.random_bytes(length)
  if type(length) ~= "number" or length < 1 or length > 4096 or length % 1 ~= 0 then
    return nil, "invalid_random_length"
  end
  local ok, rand = pcall(require, "openssl.rand")
  if not ok then return nil, "secure_random_unavailable" end
  local success, value = pcall(rand.bytes, length)
  if not success or type(value) ~= "string" or #value ~= length then
    return nil, "secure_random_failed"
  end
  return value
end

-- Hash an opaque bearer token before it is persisted in the credential store.
function M.sha256(value)
  local ok, digest = pcall(require, "openssl.digest")
  if not ok then return nil, "sha256_unavailable" end
  local success, result = pcall(function()
    local ctx = assert(digest.new("sha256"))
    assert(ctx:update(tostring(value or "")))
    return hex(ctx:final())
  end)
  if not success then return nil, "sha256_failed" end
  return result
end

-- Generate a high-entropy bearer token encoded as lowercase hexadecimal.
function M.random_token(byte_count)
  local bytes, err = M.random_bytes(byte_count or 32)
  if not bytes then return nil, err end
  return hex(bytes)
end

-- Compare equal-length secrets without exiting at the first differing byte.
function M.constant_time_equals(left, right)
  if type(left) ~= "string" or type(right) ~= "string" or #left ~= #right then return false end
  local diff = 0
  for index = 1, #left do diff = diff | (left:byte(index) ~ right:byte(index)) end
  return diff == 0
end

-- Create a six-digit pairing code with rejection sampling to avoid modulo bias.
function M.pairing_code()
  local limit = math.floor(4294967296 / 1000000) * 1000000
  for _ = 1, 8 do
    local bytes, err = M.random_bytes(4)
    if not bytes then return nil, err end
    local value = ((bytes:byte(1) * 256 + bytes:byte(2)) * 256 + bytes:byte(3)) * 256 + bytes:byte(4)
    if value < limit then return string.format("%06d", value % 1000000) end
  end
  return nil, "pairing_code_generation_failed"
end

return M
