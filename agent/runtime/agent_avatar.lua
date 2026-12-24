-- agent_avatar.lua — Armazenamento, validação, sanitização de SVG e cache por hash de avatar por agente.
local json = require("json")
local ioh = require("agent.runtime.agent_identity_io")
local identity = require("agent.runtime.agent_identity")
local M = {}

M.LIMITS = {
  svg = 200 * 1024,
  image = 2 * 1024 * 1024,
  video = 5 * 1024 * 1024,
}
M.ALLOWED_EXT = {
  svg = { mime = "image/svg+xml", kind = "svg" },
  png = { mime = "image/png", kind = "image" },
  jpg = { mime = "image/jpeg", kind = "image" },
  jpeg = { mime = "image/jpeg", kind = "image" },
  webp = { mime = "image/webp", kind = "image" },
  mp4 = { mime = "video/mp4", kind = "video" },
  webm = { mime = "video/webm", kind = "video" },
}
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

function M.b64_encode(data)
  local s = tostring(data or "")
  return ((s:gsub(".", function(x)
    local r, b = "", x:byte()
    for i = 8, 1, -1 do r = r .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and "1" or "0") end
    return r
  end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
    if #x < 6 then return "" end
    local c = 0
    for i = 1, 6 do c = c + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0) end
    return B64:sub(c + 1, c + 1)
  end) .. ({ "", "==", "=" })[#s % 3 + 1])
end

function M.b64_decode(data)
  local s = tostring(data or ""):gsub("[^" .. B64 .. "=]", "")
  return (s:gsub(".", function(x)
    if x == "=" then return "" end
    local r, f = "", (B64:find(x, 1, true) - 1)
    for i = 6, 1, -1 do r = r .. (f % 2 ^ i - f % 2 ^ (i - 1) > 0 and "1" or "0") end
    return r
  end):gsub("%d%d%d?%d?%d?%d?%d?%d?", function(x)
    if #x ~= 8 then return "" end
    local c = 0
    for i = 1, 8 do c = c + (x:sub(i, i) == "1" and 2 ^ (8 - i) or 0) end
    return string.char(c)
  end))
end

-- Sanitização estrita de SVG: bloqueia scripts, handlers, foreignObject e links externos.
function M.sanitize_svg(raw)
  if type(raw) ~= "string" or raw == "" then return nil, "empty_svg" end
  if #raw > M.LIMITS.svg then return nil, "avatar_too_large" end
  local low = raw:lower()
  if not low:find("<svg", 1, true) then return nil, "invalid_svg" end
  local blocked = {
    "<script", "</script", "<foreignobject", "<iframe", "<embed", "<object",
    "javascript:", "vbscript:", "data:text/html", "@import",
    'href="http', "href='http", 'href="//', "href='//",
    'xlink:href="http', "xlink:href='http", "url(http", "url(//",
  }
  for _, pat in ipairs(blocked) do
    if low:find(pat, 1, true) then return nil, "unsafe_svg" end
  end
  if low:find("%son[a-z]+%s*=") then return nil, "unsafe_svg" end
  return raw
end

local function read_meta(dir)
  local raw = ioh.read_raw(dir .. "/avatar.meta.json")
  if not raw then return nil end
  local ok, tbl = pcall(json.decode, raw)
  if ok and type(tbl) == "table" and type(tbl.ext) == "string" then return tbl end
  return nil
end

local function update_identity_avatar(dir, val)
  local jp = dir .. "/identity.json"
  local raw = ioh.read_raw(jp)
  if not raw then return end
  local ok, tbl = pcall(json.decode, raw)
  if ok and type(tbl) == "table" then
    tbl.avatar = val
    ioh.atomic_write(jp, json.encode(tbl) .. "\n")
  end
end

function M.read_avatar(agent_id, cfg, meta_only)
  local ag, err = identity.resolve_agent(agent_id, cfg)
  if not ag then return nil, err end
  local meta = read_meta(ag.workspace_abs)
  if not meta then return { agent_id = ag.id, is_default = true, hash = "" } end
  local path = ag.workspace_abs .. "/avatar." .. meta.ext
  local raw = ioh.read_raw(path)
  if not raw then return { agent_id = ag.id, is_default = true, hash = "" } end
  local out = {
    agent_id = ag.id,
    is_default = false,
    ext = meta.ext,
    mime = meta.mime,
    size_bytes = #raw,
    hash = meta.hash or ioh.revision(raw),
  }
  if not meta_only and #raw <= 1400 * 1024 then
    out.data_base64 = M.b64_encode(raw)
  elseif not meta_only then
    out.too_large_for_inline = true
  end
  return out
end

function M.write_avatar(agent_id, ext, data_b64, cfg)
  local ag, err = identity.resolve_agent(agent_id, cfg)
  if not ag then return nil, err end
  local e = tostring(ext or ""):lower():gsub("^%.", "")
  local spec = M.ALLOWED_EXT[e]
  if not spec then return nil, { code = "invalid_avatar_format" } end
  local raw = M.b64_decode(data_b64 or "")
  if #raw == 0 then return nil, { code = "empty_avatar" } end
  if #raw > M.LIMITS[spec.kind] then return nil, { code = "avatar_too_large" } end
  if spec.kind == "svg" then
    local _, serr = M.sanitize_svg(raw)
    if serr then return nil, { code = serr } end
  end
  local old = read_meta(ag.workspace_abs)
  if old and old.ext ~= e then os.remove(ag.workspace_abs .. "/avatar." .. old.ext) end
  local fname = "avatar." .. e
  local ok, werr = ioh.atomic_write(ag.workspace_abs .. "/" .. fname, raw)
  if not ok then return nil, { code = "write_failed", message = tostring(werr) } end
  local hash = ioh.revision(raw)
  local meta = { ext = e, mime = spec.mime, size_bytes = #raw, hash = hash }
  ioh.atomic_write(ag.workspace_abs .. "/avatar.meta.json", json.encode(meta) .. "\n")
  update_identity_avatar(ag.workspace_abs, fname)
  return { agent_id = ag.id, is_default = false, ext = e, mime = spec.mime, size_bytes = #raw, hash = hash }
end

function M.delete_avatar(agent_id, cfg)
  local ag, err = identity.resolve_agent(agent_id, cfg)
  if not ag then return nil, err end
  local old = read_meta(ag.workspace_abs)
  if old and old.ext then os.remove(ag.workspace_abs .. "/avatar." .. old.ext) end
  os.remove(ag.workspace_abs .. "/avatar.meta.json")
  update_identity_avatar(ag.workspace_abs, "")
  return { agent_id = ag.id, is_default = true, hash = "" }
end

return M
