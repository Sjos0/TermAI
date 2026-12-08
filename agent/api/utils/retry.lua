local M = {}

-- Calculate the configured static or exponential retry delay.
function M.wait_time(attempt, rcfg)
  if rcfg.mode == "static" then return rcfg.static end
  return math.min(2 ^ (attempt - 1), rcfg.rmax)
end

-- Recognize provider messages that indicate context-window overflow.
function M.is_overflow_error(reason)
  if not reason then return false end
  local lower = reason:lower()
  return lower:match("request_too_large")
    or lower:match("context.length.exceeded")
    or lower:match("input exceeds the maximum")
    or lower:match("too many tokens")
    or lower:match("maximum context length")
end

return M
