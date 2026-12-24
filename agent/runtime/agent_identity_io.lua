-- agent_identity_io.lua — Hash, escrita atômica, validação, migração e formatação de identidade.
local json = require("json")
local M = {}

local IDENTITY_FIELDS = { "nome", "papel", "tom", "emoji", "avatar" }
local USER_FIELDS = { "nome", "como_chamar", "fuso", "preferencias", "notas" }

local function trim(s) return (tostring(s or ""):match("^%s*(.-)%s*$")) or "" end

function M.read_raw(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local c = f:read("*a"); f:close(); return c
end

function M.file_exists(path)
  local f = io.open(path, "r")
  if f then f:close(); return true end
  return false
end

-- Hash FNV-1a 64-bit em Lua 5.4 puro para controle de concorrência (revisão).
function M.revision(content)
  local s, h = tostring(content or ""), 0xcbf29ce484222325
  for i = 1, #s do
    h = (h ~ string.byte(s, i)) * 0x100000001b3
  end
  return string.format("%016x", h)
end

function M.atomic_write(path, content)
  local tmp = string.format("%s.tmp.%d.%d", path, os.time(), math.random(100000, 999999))
  local f, err = io.open(tmp, "w")
  if not f then return false, err or "write_failed" end
  local ok, werr = f:write(content or ""); f:close()
  if not ok then os.remove(tmp); return false, werr or "write_failed" end
  local rok, rerr = os.rename(tmp, path)
  if not rok then os.remove(tmp); return false, rerr or "rename_failed" end
  return true
end

local function validate_schema(tbl, fields)
  if type(tbl) ~= "table" then return nil, "invalid_schema" end
  local clean = {}
  for _, k in ipairs(fields) do
    local v = tbl[k]
    if v ~= nil and type(v) ~= "string" then return nil, "invalid_schema" end
    clean[k] = v or ""
  end
  return clean
end

function M.validate_identity(tbl) return validate_schema(tbl, IDENTITY_FIELDS) end
function M.validate_user(tbl) return validate_schema(tbl, USER_FIELDS) end

function M.migrate_identity_md(dir)
  local jp, mp, bp = dir .. "/identity.json", dir .. "/IDENTITY.md", dir .. "/IDENTITY.md.bak"
  if M.file_exists(jp) or not M.file_exists(mp) then return end
  local raw = M.read_raw(mp) or ""
  if not M.file_exists(bp) then M.atomic_write(bp, raw) end
  local nome, rest = raw:match("^%s*#%s+([^\r\n]+)\r?\n?(.*)$")
  local obj = { nome = trim(nome or ""), papel = trim(rest or raw), tom = "", emoji = "", avatar = "" }
  M.atomic_write(jp, json.encode(obj))
end

function M.migrate_user_md(dir)
  local jp, mp, bp = dir .. "/user.json", dir .. "/USER.md", dir .. "/USER.md.bak"
  if M.file_exists(jp) or not M.file_exists(mp) then return end
  local raw = M.read_raw(mp) or ""
  if not M.file_exists(bp) then M.atomic_write(bp, raw) end
  local obj = { nome = "", como_chamar = "", fuso = "", preferencias = "", notas = "" }
  local unmapped = {}
  for line in (raw .. "\n"):gmatch("([^\r\n]*)\r?\n") do
    local k, v = line:match("^%s*%-?%s*%*?%*?([^:*]+)%*?%*?:%s*(.+)$")
    local kl = k and trim(k):lower() or ""
    if kl == "nome" then obj.nome = trim(v)
    elseif kl == "como chamar" or kl == "apelido" then obj.como_chamar = trim(v)
    elseif kl == "fuso" or kl == "fuso horário" or kl == "timezone" then obj.fuso = trim(v)
    elseif kl == "preferências" or kl == "preferencias" then obj.preferencias = trim(v)
    elseif trim(line) ~= "" then unmapped[#unmapped + 1] = line end
  end
  obj.notas = table.concat(unmapped, "\n")
  M.atomic_write(jp, json.encode(obj))
end

function M.format_prompt_block(dir, kind)
  if kind == "identity" then
    M.migrate_identity_md(dir)
    local raw = M.read_raw(dir .. "/identity.json")
    local ok, d = false, nil
    if raw then ok, d = pcall(json.decode, raw) end
    if ok and type(d) == "table" then
      local lines = { "## IDENTIDADE DO AGENTE" }
      if d.nome ~= "" and d.nome then lines[#lines + 1] = "- Nome: " .. d.nome end
      if d.papel ~= "" and d.papel then lines[#lines + 1] = "- Papel: " .. d.papel end
      if d.tom ~= "" and d.tom then lines[#lines + 1] = "- Tom: " .. d.tom end
      if d.emoji ~= "" and d.emoji then lines[#lines + 1] = "- Emoji: " .. d.emoji end
      return table.concat(lines, "\n")
    end
    return M.read_raw(dir .. "/IDENTITY.md") or ""
  elseif kind == "user" then
    M.migrate_user_md(dir)
    local raw = M.read_raw(dir .. "/user.json")
    local ok, d = false, nil
    if raw then ok, d = pcall(json.decode, raw) end
    if ok and type(d) == "table" then
      local lines = { "## USUÁRIO" }
      if d.nome ~= "" and d.nome then lines[#lines + 1] = "- Nome: " .. d.nome end
      if d.como_chamar ~= "" and d.como_chamar then lines[#lines + 1] = "- Como chamar: " .. d.como_chamar end
      if d.fuso ~= "" and d.fuso then lines[#lines + 1] = "- Fuso: " .. d.fuso end
      if d.preferencias ~= "" and d.preferencias then lines[#lines + 1] = "- Preferências: " .. d.preferencias end
      if d.notas ~= "" and d.notas then lines[#lines + 1] = "\n" .. d.notas end
      return table.concat(lines, "\n")
    end
    return M.read_raw(dir .. "/USER.md") or ""
  end
  return ""
end

return M
