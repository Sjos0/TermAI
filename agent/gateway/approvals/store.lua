-- Estado limitado de aprovações pendentes, vinculado a sessão/run.
local runtime = require("agent.runtime")
local events = require("agent.runtime.events")
local crypto = require("agent.gateway.crypto")
local pending, resolved = {}, {}
local MAX_PENDING, MAX_RESOLVED, RESOLVED_TTL = 32, 256, 120
local M = {}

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

function M.get(approval_id)
  local entry = pending[approval_id] or resolved[approval_id]
  if entry and entry.resolvedAt and os.time() - entry.resolvedAt > RESOLVED_TTL then
    resolved[approval_id] = nil
    return nil
  end
  return entry
end

function M.remove(approval_id)
  local entry = pending[approval_id]
  pending[approval_id] = nil
  if not entry or not entry.decision then return end
  resolved[approval_id] = {
    approvalId = entry.approvalId, sessionId = entry.sessionId,
    runId = entry.runId, decision = entry.decision, resolvedAt = os.time(),
  }
  local count, oldest_id, oldest_at = 0, nil, nil
  for id, item in pairs(resolved) do
    count = count + 1
    if not oldest_at or item.resolvedAt < oldest_at then oldest_id, oldest_at = id, item.resolvedAt end
  end
  if count > MAX_RESOLVED and oldest_id then resolved[oldest_id] = nil end
end

function M.decide(session_id, approval_id, decision)
  if decision ~= "once" and decision ~= "deny" and decision ~= "cancel" then
    return nil, { code = "invalid_approval_decision" }
  end
  local entry = M.get(approval_id)
  if not entry then return nil, { code = "approval_not_found" } end
  if entry.sessionId ~= session_id then return nil, { code = "approval_session_mismatch" } end
  if entry.decision then
    if entry.decision == decision then return true, { idempotent = true } end
    return nil, { code = "approval_already_decided" }
  end
  if entry.expiresAt <= os.time() then
    pending[approval_id] = nil
    return nil, { code = "approval_expired" }
  end
  local active = runtime.active_run()
  if not active or active.runId ~= entry.runId or active.sessionId ~= session_id then
    return nil, { code = "approval_run_inactive" }
  end
  if active.cancelRequested then return nil, { code = "approval_run_cancelled" } end
  entry.decision = decision
  return true
end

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
    events.publish("approval.expired", entry.sessionId, entry.runId, {
      approvalId = entry.approvalId, reason = entry.expireReason,
    })
  end
end

function M.pending_count()
  local count = 0
  for _ in pairs(pending) do count = count + 1 end
  return count
end

return M
