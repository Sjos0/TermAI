-- reader/legacy.lua — Leitura e assinatura do transcript JSONL legado.
local json = require("json")
local common = require("session.store.common")
local M = {}

local function signature(raw)
  local hash = 2166136261
  for index = 1, #raw do
    hash = (hash * 16777619 + raw:byte(index)) % 4294967296
  end
  return tostring(#raw) .. ":" .. tostring(hash)
end

function M.read(session_id)
  local path = common.jsonl_path(session_id)
  if not path then return {}, nil end
  local file = io.open(path, "r")
  if not file then return {}, "missing" end
  local raw = file:read("*a")
  file:close()
  local entries, line_number = {}, 0
  for line in (raw .. "\n"):gmatch("(.-)\n") do
    line_number = line_number + 1
    if line:match("%S") then
      local ok, entry = pcall(json.decode, line)
      if ok and type(entry) == "table" then
        if entry.type == "message" and not entry.id then
          entry.id = "legacy:" .. session_id .. ":" .. tostring(line_number)
        end
        entries[#entries + 1] = entry
      end
    end
  end
  return entries, signature(raw)
end

return M
