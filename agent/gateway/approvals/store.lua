-- Estado limitado de aprovações pendentes, vinculado a sessão/run.
local runtime = require("agent.runtime")
local events = require("agent.runtime.events")
local crypto = require("agent.gateway.crypto")
local M, pending = {}, {}
local MAX_PENDING = 32

local function safe_text(value, limit)
  local text = tostring(value or ""):gsub("[%c]", " ")
  return #text > limit and (text:sub(1, limit) .. "…") or text
end

local function safe_warnings(warnings)
  local result = {}
  for _, warning in ipairs(warnings or {}) do
    result[#result + 1] = {
      type = safe_text(warning.type, 40), message = safe_text(warning.message, 180),
    }
  end
  return result
end

-- Create and publish a bounded approval request for the active Gateway run.
function M.create(run, details, timeout)
  local count = 0
  for _ in pairs(pending) do count = count + 1 end
  if count >= MAX_PENDING then return nil, "approval_capacity" end
  local approval_id, err = crypto.random_token(16)
  if not approval_id then return nil, err end
  local created = os.time()
  local entry = {
    approvalId = approval_id, sessionId = run.sessionId, runId = run.runId,
    toolName = safe_text(details.toolName, 80), command = safe_text(details.command, 320),
    failedSub = safe_text(details.failedSub, 220), warnings = safe_warnings(details.warnings),
    createdAt = created, expiresAt = created + timeout,
  }
  pending[approval_id] = entry
  events.publish("approval.requested", run.sessionId, run.runId, {
    approvalId = approval_id, toolName = entry.toolName, command = entry.command,
    failedSub = entry.failedSub, warnings = entry.warnings, expiresAt = entry.expiresAt,
  })
  return entry
end

function M.get(approval_id) return pending[approval_id] end
function M.remove(approval_id) pending[approval_id] = nil end

-- Resolve only an approval owned by the active run and requested session.
function M.decide(session_id, approval_id, decision)
  if decision ~= "once" and decision ~= "deny" and decision ~= "cancel" then
    return nil, { code = "invalid_approval_decision" }
  end
  local entry = pending[approval_id]
  if not entry then return nil, { code = "approval_not_found" } end
  if entry.sessionId ~= session_id then return nil, { code = "approval_session_mismatch" } end
  if entry.expiresAt <= os.time() then
    pending[approval_id] = nil
    return nil, { code = "approval_expired" }
  end
  local active = runtime.active_run()
  if not active or active.runId ~= entry.runId or active.sessionId ~= session_id then
    return nil, { code = "approval_run_inactive" }
  end
  if entry.decision then return nil, { code = "approval_already_decided" } end
  entry.decision = decision
  return true
end

-- List safe pending metadata for one authorized session.
function M.pending_for(session_id)
  local result, now = {}, os.time()
  for _, entry in pairs(pending) do
    if entry.sessionId == session_id and entry.expiresAt > now then
      result[#result + 1] = {
        approvalId = entry.approvalId, runId = entry.runId, toolName = entry.toolName,
        command = entry.command, failedSub = entry.failedSub, warnings = entry.warnings,
        createdAt = entry.createdAt, expiresAt = entry.expiresAt,
      }
    end
  end
  table.sort(result, function(left, right) return left.createdAt < right.createdAt end)
  return result
end

function M.expire_all(reason)
  for _, entry in pairs(pending) do
    entry.decision, entry.expireReason = "cancel", reason or "gateway_shutdown"
  end
end

function M.pending_count()
  local count = 0
  for _ in pairs(pending) do count = count + 1 end
  return count
end

return M
