-- Verificações reais das permissões privadas do armazenamento da Issue #383.
local M = {}

local SEP = package.config:sub(1, 1)

local function shell_quote(value)
  if SEP == "\\" then return '"' .. value:gsub('"', '""') .. '"' end
  return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function command_succeeded(ok, _, code)
  return ok == true or ok == 0 or code == 0
end

function M.check_acl(check, path)
  if SEP ~= "\\" then
    local command = "stat -c '%a' " .. shell_quote(path)
      .. " 2>/dev/null || stat -f '%Lp' " .. shell_quote(path) .. " 2>/dev/null"
    local pipe = io.popen(command, "r")
    local mode = pipe and pipe:read("*l") or nil
    local ok, reason, code
    if pipe then ok, reason, code = pipe:close() end
    check(mode == "700" and command_succeeded(ok, reason, code),
      "diretório de sessões tem permissões POSIX privadas 700")
    return
  end

  local pipe = io.popen("icacls " .. shell_quote(path) .. " 2>nul", "r")
  if not pipe then
    check(false, "consulta da ACL Windows foi executada")
    return
  end
  local output = pipe:read("*a") or ""
  local ok, reason, code = pipe:close()
  check(command_succeeded(ok, reason, code), "consulta da ACL Windows foi concluída")

  local username = (os.getenv("USERNAME") or ""):lower()
  local expected_entries, unexpected_entries, valid_user_entry = 0, 0, false
  for line in output:gmatch("[^\r\n]+") do
    local principal, permissions = line:match("^(.*):%s*(%b().*)$")
    if principal and permissions:find("%(") then
      local normalized = principal:lower()
      local suffix = "\\" .. username
      local is_current_user = normalized == username
        or normalized:sub(-#suffix) == suffix
      if is_current_user then
        expected_entries = expected_entries + 1
        valid_user_entry = permissions:find("%(OI%)%(CI%)%(F%)") ~= nil
          and permissions:find("%(I%)") == nil
      else
        unexpected_entries = unexpected_entries + 1
      end
    end
  end
  local acl_ok = username ~= "" and expected_entries == 1 and valid_user_entry
    and unexpected_entries == 0
  check(acl_ok,
    "ACL Windows contém somente o usuário atual com Full Control e sem herança")
  return acl_ok, output, {
    username = username,
    expected_entries = expected_entries,
    unexpected_entries = unexpected_entries,
    valid_user_entry = valid_user_entry,
  }
end

return M
