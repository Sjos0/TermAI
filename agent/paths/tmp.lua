-- agent/paths/tmp.lua — diretório temporário único (#207).
local M = {}
local _cached

-- Primeiro diretório gravável, sem cache (respeita mudança de TMPDIR).
function M.writable()
  local home = os.getenv("HOME") or ""
  local own = home ~= "" and (home .. "/.TermAI/tmp") or nil
  local candidates = {}
  local function add(d) if d and d ~= "" then candidates[#candidates + 1] = d end end
  add(os.getenv("TMPDIR"))
  add("/data/data/com.termux/files/usr/tmp")
  add(own)
  add("/tmp")
  for _, d in ipairs(candidates) do
    if d == own then
      os.execute("mkdir -p '" .. d:gsub("'", "'\\''") .. "' 2>/dev/null")
    end
    local probe = d .. "/.ta_wprobe_" .. tostring(os.time())
    local f = io.open(probe, "w")
    if f then
      f:close(); os.remove(probe)
      return d
    end
  end
  return nil
end

function M.dir()
  if not _cached then _cached = M.writable() end
  return _cached or os.getenv("TMPDIR") or "/tmp"
end

return M
