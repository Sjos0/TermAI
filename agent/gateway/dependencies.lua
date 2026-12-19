-- Carregador portátil das dependências opcionais do Gateway via LuaRocks.
local M = {}
local function append(current, value)
  if not current:find(value, 1, true) then return current .. ";" .. value end
  return current
end

local function add_tree(root, version)
  if not root or root == "" then return end
  local share, lib = root .. "/share/lua/" .. version, root .. "/lib/lua/" .. version
  package.path = append(package.path, share .. "/?.lua")
  package.path = append(package.path, share .. "/?/init.lua")
  for _, ext in ipairs({ "so", "dll", "dylib" }) do
    package.cpath = append(package.cpath, lib .. "/?." .. ext)
  end
end

local function add_user_trees()
  local home = os.getenv("HOME") or os.getenv("USERPROFILE")
  local appdata, prefix = os.getenv("APPDATA"), os.getenv("PREFIX")
  local version = _VERSION:match("(%d+%.%d+)") or "5.4"
  if home then
    add_tree(home .. "/.luarocks", version)
    add_tree(home .. "/.local", version)
    add_tree(home .. "/AppData/Roaming/LuaRocks", version)
  end
  if appdata then add_tree(appdata .. "/LuaRocks", version) end
  if prefix then add_tree(prefix, version) end
end

local function load_crypto()
  add_user_trees()
  pcall(require, "luarocks.loader")
  local modules = {}
  for _, name in ipairs({ "openssl.rand", "openssl.digest" }) do
    local ok, value = pcall(require, name)
    if not ok then
      return nil, { code = "gateway_dependency_missing", module = name, detail = tostring(value) }
    end
    modules[name] = value
  end
  return true, modules
end

-- Load only when an explicit Gateway/device-management command is invoked.
function M.load_crypto()
  return load_crypto()
end

function M.load()
  add_user_trees()
  pcall(require, "luarocks.loader")
  local modules = {}
  for _, name in ipairs({ "socket", "ssl", "copas", "copas.http" }) do
    local ok, value = pcall(require, name)
    if not ok then
      return nil, { code = "gateway_dependency_missing", module = name, detail = tostring(value) }
    end
    modules[name] = value
  end
  local crypto_ok, crypto_modules = load_crypto()
  if not crypto_ok then return nil, crypto_modules end
  for name, value in pairs(crypto_modules) do modules[name] = value end
  return true, modules
end

return M
