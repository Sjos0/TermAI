-- Leitura e gravação atômica do token store com permissões privadas.
local json = require("json")
local fs = require("session.store.common.fs")
local permissions = require("session.store.common.fs_permissions")
local state = require("agent.gateway.store.state")
local crypto = require("agent.gateway.crypto")
local M = {}
local SEP = package.config:sub(1, 1)

local function quote(value)
  if SEP == "\\" then return '"' .. value:gsub('"', '""') .. '"' end
  return "'" .. value:gsub("'", "'\\''") .. "'"
end

-- Load an existing store; malformed or unreadable files fail closed.
function M.load()
  if fs.path_has_symlink(state.directory) or fs.path_has_symlink(state.file_path) then
    return nil, { code = "token_store_symlink" }
  end
  local ok, err = fs.ensure_directory(state.directory)
  if not ok then return nil, { code = "token_store_directory_failed", detail = err } end
  local exists = false
  for _, name in ipairs(fs.list_files(state.directory)) do
    if name == "tokens.json" or state.file_path:match("([^" .. SEP .. "]+)$") == name then exists = true end
  end
  if not exists then state.devices, state.loaded = {}, true; return true end
  local private, permission_error = permissions.apply_file(state.file_path, SEP, quote)
  if not private then
    return nil, { code = "token_store_permissions_failed", detail = permission_error }
  end
  local file = io.open(state.file_path, "rb")
  if not file then return nil, { code = "token_store_unreadable" } end
  local raw = file:read("*a") or ""
  file:close()
  local decoded_ok, decoded = pcall(json.decode, raw)
  if not decoded_ok or type(decoded) ~= "table" or decoded.version ~= 1
    or type(decoded.devices) ~= "table" then
    return nil, { code = "token_store_invalid" }
  end
  state.devices, state.loaded = decoded.devices, true
  return true
end

-- Atomically persist hashed credentials and restrict the file to its owner.
function M.save()
  if not state.loaded then
    local ok, err = M.load()
    if not ok then return nil, err end
  end
  local ok, err = fs.ensure_directory(state.directory)
  if not ok then return nil, { code = "token_store_directory_failed", detail = err } end
  if fs.path_has_symlink(state.file_path) then return nil, { code = "token_store_symlink" } end
  local raw = json.encode({ version = 1, devices = state.devices })
  local suffix, random_error = crypto.random_token(8)
  if not suffix then return nil, { code = random_error } end
  local temp = state.file_path .. ".tmp-" .. suffix
  if not fs.prepare_temp_file(temp) then return nil, { code = "token_store_temp_invalid" } end
  local file = io.open(temp, "wb")
  if not file then return nil, { code = "token_store_write_failed" } end
  local wrote, write_error = file:write(raw)
  local closed, close_error = file:close()
  if not wrote or not closed then
    os.remove(temp)
    return nil, { code = "token_store_write_failed", detail = tostring(write_error or close_error) }
  end
  local secure, secure_error = permissions.apply_file(temp, SEP, quote)
  if not secure then os.remove(temp); return nil, { code = "token_store_permissions_failed", detail = secure_error } end
  if SEP == "\\" then os.remove(state.file_path) end
  local renamed, rename_error = os.rename(temp, state.file_path)
  if not renamed then os.remove(temp); return nil, { code = "token_store_replace_failed", detail = tostring(rename_error) } end
  return true
end

return M
