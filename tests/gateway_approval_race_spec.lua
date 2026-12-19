package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local active, sequence, sleep_count = {
  runId = "run-1", sessionId = "session-a", source = "gateway", cancelRequested = false,
}, 0, 0
local events = {}
local runtime = { active_run = function() return active end }
local store
package.loaded["agent.runtime"] = runtime
package.loaded["agent.runtime.events"] = { publish = function(kind, sid, rid, payload)
  events[#events + 1] = { kind, sid, rid, payload }
end }
package.loaded["agent.gateway.crypto"] = { random_token = function()
  sequence = sequence + 1
  return "approval-" .. tostring(sequence)
end }
package.loaded["socket"] = { gettime = function() return os.clock() end }
package.loaded["copas"] = { sleep = function()
  sleep_count = sleep_count + 1
  local entry = store.get("approval-" .. tostring(sequence))
  if entry and not entry.decision then
    assert(store.decide("session-a", entry.approvalId, "once"))
    active.cancelRequested = true
  end
end }
store = require("agent.gateway.approvals.store")
local backend = require("agent.gateway.approvals.backend")

local entry = assert(store.create(active, { toolName = "bash" }, 60))
assert(store.decide("session-a", entry.approvalId, "once"))
local repeated, repeated_meta = store.decide("session-a", entry.approvalId, "once")
assert(repeated and repeated_meta.idempotent)
local conflict, conflict_error = store.decide("session-a", entry.approvalId, "deny")
assert(not conflict and conflict_error.code == "approval_already_decided")
store.remove(entry.approvalId)
assert(store.get(entry.approvalId).decision == "once")
local after_remove = assert(store.decide("session-a", entry.approvalId, "once"))
assert(after_remove)
local conflicting, conflict_error = store.decide("session-a", entry.approvalId, "deny")
assert(not conflicting and conflict_error.code == "approval_already_decided")

active.cancelRequested = true
local cancelled = assert(store.create(active, { toolName = "bash" }, 60))
local rejected, reject_error = store.decide("session-a", cancelled.approvalId, "once")
assert(not rejected and reject_error.code == "approval_run_cancelled")
store.remove(cancelled.approvalId)

active.cancelRequested, sleep_count = false, 0
assert(backend.wait_for_decision({ toolName = "bash" }) == "once")
active.cancelRequested, sleep_count = false, 0
local decision = backend.ask_tool("bash", "echo safe", nil, {})
assert(decision == "cancel", "stop after approval but before tool dispatch must suppress the tool")
assert(#events > 0)
print("gateway_approval_race_spec: OK")
