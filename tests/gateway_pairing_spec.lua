package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local next_code = "123456"
package.loaded["agent.gateway.crypto"] = {
  pairing_code = function()
    local code = next_code
    next_code = code == "123456" and "654321" or "123456"
    return code
  end,
}
local issued = 0
package.loaded["agent.gateway.store"] = {
  issue = function(name, scopes)
    issued = issued + 1
    return "bearer-token-" .. issued, { id = "device-" .. issued, name = name, scopes = scopes }
  end,
}
local pairing = require("agent.gateway.pairing")
local code, expiry = pairing.create("Android principal")
assert(code == "123456" and expiry > os.time(), "pairing code is generated with an expiry")
local token, device = pairing.exchange(code)
assert(token == "bearer-token-1" and device.name == "Android principal", "code exchanges for a device token")
local reused, reuse_error = pairing.exchange(code)
assert(not reused and reuse_error.code == "invalid_or_expired_pairing_code", "pairing code is one-time")
local expired = assert(pairing.create("Expired device", nil, -1))
local expired_token, expired_error = pairing.exchange(expired)
assert(not expired_token and expired_error.code == "invalid_or_expired_pairing_code", "expired codes are rejected")
assert(issued == 1, "invalid and reused codes do not issue credentials")
print("gateway_pairing_spec: OK")

local malformed = { "12345", "1234567", "12x456", "", 123456 }
for _, invalid in ipairs(malformed) do
  local invalid_token, invalid_error = pairing.exchange(invalid)
  assert(not invalid_token and invalid_error.code == "invalid_pairing_code",
    "malformed pairing credentials are rejected before token issuance")
end
assert(issued == 1, "malformed, expired and reused credentials never issue another token")
print("gateway_pairing_spec: malformed-code matrix: OK")
