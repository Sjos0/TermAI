package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local ok, missing = require("agent.gateway.dependencies").load()
if not ok then print("gateway_store_spec: SKIP (missing " .. tostring(missing.module) .. ")"); return end
local store = require("agent.gateway.store")
local sep = package.config:sub(1, 1)
local base = os.tmpname(); os.remove(base)
local directory = base .. "_termai_gateway_store"
local path = directory .. sep .. "tokens.json"
store.configure(path)

local token, device = store.issue("Android\nDevice")
assert(token and #token == 64 and device.id and device.name == "Android Device")
assert(store.authenticate(token, "sessions:read").id == device.id)
local missing_scope, scope_error = store.authenticate(token, "devices:manage")
assert(not missing_scope and scope_error.code == "insufficient_scope")
assert(not store.issue("bad", { "gateway:admin" }))
local model_token, model_device = store.issue("Model admin", { "models:write" })
assert(model_token and store.authenticate(model_token, "models:write").id == model_device.id)
assert(not store.authenticate(model_token, "messages:write"))
assert(not store.issue("bad", {}), "empty scopes are rejected")

local file = assert(io.open(path, "rb"))
local raw = file:read("*a"); file:close()
assert(not raw:find(token, 1, true), "raw bearer token is never persisted")
assert(raw:find(assert(require("agent.gateway.crypto").sha256(token)), 1, true),
  "only the token digest is persisted")
if sep ~= "\\" then
  local pipe = assert(io.popen("stat -c %a " .. path, "r"))
  local file_mode = pipe:read("*l"); pipe:close()
  assert(file_mode == "600", "credential file is owner-only")
  pipe = assert(io.popen("stat -c %a " .. directory, "r"))
  local dir_mode = pipe:read("*l"); pipe:close()
  assert(dir_mode == "700", "credential directory is owner-only")
end

local rotated, rotated_device = store.rotate(token)
assert(rotated and rotated_device.tokenVersion == 2)
assert(not store.authenticate(token), "old token is invalid after rotation")
assert(store.authenticate(rotated, "messages:write").id == device.id)
store.configure(path)
assert(store.load())
assert(store.authenticate(rotated).id == device.id, "rotated token survives reload")
assert(store.revoke(device.id))
assert(not store.authenticate(rotated), "revoked token is invalid")
local devices = assert(store.list_devices())
local original_revoked = false
for _, record in ipairs(devices) do
  if record.id == device.id then original_revoked = record.revokedAt ~= nil and record.tokenHash == nil end
end
assert(#devices == 2 and original_revoked, "revoked credentials remain listed without token hashes")

local bad_path = directory .. sep .. "bad.json"
local bad_file = assert(io.open(bad_path, "wb")); bad_file:write("{"); bad_file:close()
store.configure(bad_path)
local loaded, load_error = store.load()
assert(not loaded and load_error.code == "token_store_invalid", "corrupt store fails closed")

if sep ~= "\\" then
  local target, link = directory .. sep .. "target", directory .. sep .. "link.json"
  local target_file = assert(io.open(target, "w")); target_file:write("{}"); target_file:close()
  assert(os.execute("ln -s " .. target .. " " .. link))
  store.configure(link)
  loaded, load_error = store.load()
  assert(not loaded and load_error.code == "token_store_symlink", "symlink store is rejected")
  os.remove(link); os.remove(target)
end
os.remove(path); os.remove(bad_path)
if sep == "\\" then os.execute("rmdir /s /q " .. directory)
else os.execute("rmdir " .. directory) end
print("gateway_store_spec: OK")
