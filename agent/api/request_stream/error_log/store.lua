local M = {}
local MAX_LOG_BYTES, MAX_BODY_CHARS = 200 * 1024, 4000

local function log_path()
  local dir = os.getenv("TMPDIR") or os.getenv("TEMP") or os.getenv("TMP")
  if not dir then dir = require("agent.paths.tmp").dir() end
  return dir .. package.config:sub(1, 1) .. "termai_api_errors.log"
end

local function rotate_if_needed(path)
  local file = io.open(path, "r")
  if not file then return end
  local size = file:seek("end")
  file:close()
  if size and size > MAX_LOG_BYTES then os.remove(path) end
end

-- Persist bounded provider diagnostics for post-mortem analysis.
function M.record(attempt, max_attempts, endpoint, reason, raw_body)
  local path = log_path()
  rotate_if_needed(path)
  local file = io.open(path, "a")
  if not file then return end
  local snippet = (raw_body or ""):sub(1, MAX_BODY_CHARS)
  file:write(string.format(
    "[%s] tentativa %d/%d endpoint=%s\n  motivo: %s\n  corpo_bruto: %s\n\n",
    os.date("%Y-%m-%d %H:%M:%S"), attempt, max_attempts,
    tostring(endpoint), tostring(reason), snippet))
  file:close()
end

return M
