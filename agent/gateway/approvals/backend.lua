-- Adapta aprovações remotas à API existente de tool/Bash, com espera cooperativa.
local copas = require("copas")
local socket = require("socket")
local runtime = require("agent.runtime")
local events = require("agent.runtime.events")
local store = require("agent.gateway.approvals.store")
local M = {}
local timeout_seconds, POLL_INTERVAL = 60, 0.05

-- Wait until the owning run is decided, cancelled, or the request expires.
function M.wait_for_decision(details)
  local run = runtime.active_run()
  if not run or run.source ~= "gateway" then return "cancel" end
  local entry = store.create(run, details, timeout_seconds)
  if not entry then return "cancel" end
  local deadline = socket.gettime() + timeout_seconds
  while socket.gettime() < deadline do
    local current = store.get(entry.approvalId)
    if current and current.decision then
      store.remove(entry.approvalId)
      events.publish("approval.resolved", run.sessionId, run.runId,
        { approvalId = entry.approvalId, decision = current.decision })
      return current.decision
    end
    local active = runtime.active_run()
    if not active or active.runId ~= run.runId or active.cancelRequested then
      store.remove(entry.approvalId)
      events.publish("approval.expired", run.sessionId, run.runId,
        { approvalId = entry.approvalId, reason = "run_cancelled" })
      return "cancel"
    end
    copas.sleep(POLL_INTERVAL)
  end
  store.remove(entry.approvalId)
  events.publish("approval.expired", run.sessionId, run.runId,
    { approvalId = entry.approvalId, reason = "timeout" })
  return "cancel"
end

function M.ask_tool(tool_name, command, failed_sub, warnings)
  local decision = M.wait_for_decision({
    toolName = tool_name, command = command, failedSub = failed_sub, warnings = warnings,
  })
  local active = runtime.active_run()
  return decision == "once" and active and not active.cancelRequested and "once" or "cancel", ""
end

function M.ask_bash(command, failed_sub)
  local decision = M.wait_for_decision({ toolName = "Exec", command = command, failedSub = failed_sub })
  local active = runtime.active_run()
  if decision == "once" and active and not active.cancelRequested then return true, "APPROVED_ONCE" end
  return false, "CANCELLED"
end

function M.configure(opts)
  local value = opts and opts.timeout_seconds
  if type(value) == "number" then timeout_seconds = math.max(5, math.min(300, value)) end
end

-- Return callbacks matching the legacy approval backend signatures.
function M.backends()
  return {
    tool = function(...) return M.ask_tool(...) end,
    bash = function(...) return M.ask_bash(...) end,
  }
end

return M
