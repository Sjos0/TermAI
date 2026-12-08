package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local dependencies = require("agent.gateway.dependencies")
local loaded, missing = dependencies.load()
if not loaded then
  print("gateway_crypto_spec: SKIP (missing optional dependency " .. tostring(missing.module) .. ")")
  return
end
local crypto = require("agent.gateway.crypto")
local bytes = assert(crypto.random_bytes(32))
assert(#bytes == 32, "CSPRNG returns the requested byte count")
local token = assert(crypto.random_token())
assert(#token == 64 and token:match("^[0-9a-f]+$"), "bearer tokens are 256-bit hex strings")
assert(crypto.sha256("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  "SHA-256 matches the standard known vector")
local code = assert(crypto.pairing_code())
assert(code:match("^%d%d%d%d%d%d$"), "pairing code is six decimal digits")
assert(crypto.constant_time_equals("abc", "abc"))
assert(not crypto.constant_time_equals("abc", "abd"))
assert(not crypto.constant_time_equals("abc", "abcd"))
assert(crypto.random_bytes(0) == nil, "invalid entropy sizes are rejected")
print("gateway_crypto_spec: OK")
