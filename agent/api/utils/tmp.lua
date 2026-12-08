local M = {}
M.BASE = (os.getenv("HOME") or "/data/data/com.termux/files/home") .. "/TermAI"
local sequence = 0

local function tmp_dir()
  return require("agent.paths.tmp").dir()
end

-- Generate a unique temporary payload path without relying on read-only /tmp.
function M.make_tmp_path()
  sequence = sequence + 1
  local pid = "0"
  local file = io.open("/proc/self/stat", "r")
  if file then
    local stat = file:read("*l") or ""
    file:close()
    pid = stat:match("^(%d+)") or "0"
  end
  return tmp_dir() .. "/ta_payload_" .. pid .. "_" .. tostring(os.time()) .. "_" .. tostring(sequence)
end

return M
