package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local ok, missing = require("agent.gateway.dependencies").load()
if not ok then print("gateway_approval_spec: SKIP (missing " .. tostring(missing.module) .. ")"); return end
package.preload["ui.stream"] = function()
  return { add_observer = function() return 1 end, remove_observer = function() end }
end
local copas = require("copas")
local runtime = require("agent.runtime")
local approvals = require("agent.gateway.approvals")

local function run_approval(decision, expected)
  local done, failure, run_id = false, nil, nil
  copas.addthread(function()
    local success, err = pcall(function()
      local result = runtime.with_turn({ session_id = "gateway-approval-test" },
        { source = "gateway" }, function(run)
          run_id = run.runId
          return { decision = approvals.ask_tool("WriteFile", "write config", "subcommand", {
            { type = "policy", message = "explicit approval required" },
          }) }
        end)
      assert(result.decision == expected, "tool backend returns the expected decision")
    end)
    if not success then failure = err end
    done = true
  end)
  copas.addthread(function()
    copas.sleep(0.05)
    local pending = approvals.pending_for("gateway-approval-test")
    assert(#pending == 1, "one approval is published for the active run")
    local entry = pending[1]
    local invalid, invalid_error = approvals.decide("other-session", entry.approvalId, "once")
    assert(not invalid and invalid_error.code == "approval_session_mismatch")
    invalid, invalid_error = approvals.decide("gateway-approval-test", entry.approvalId, "always")
    assert(not invalid and invalid_error.code == "invalid_approval_decision")
    assert(approvals.decide("gateway-approval-test", entry.approvalId, decision))
  end)
  while not done do copas.step() end
  assert(not failure, tostring(failure))
  assert(approvals.pending_count() == 0, "resolved approvals are removed")
  return run_id
end

run_approval("once", "once")
run_approval("deny", "cancel")

local bash_done, bash_failure = false, nil
copas.addthread(function()
  local success, err = pcall(function()
    runtime.with_turn({ session_id = "gateway-bash-test" }, { source = "gateway" }, function()
      local allowed, approval_type = approvals.ask_bash("rm example.txt", nil)
      assert(allowed and approval_type == "APPROVED_ONCE")
    end)
  end)
  if not success then bash_failure = err end
  bash_done = true
end)
copas.addthread(function()
  copas.sleep(0.05)
  local pending = approvals.pending_for("gateway-bash-test")
  assert(#pending == 1)
  assert(approvals.decide("gateway-bash-test", pending[1].approvalId, "once"))
end)
while not bash_done do copas.step() end
assert(not bash_failure, tostring(bash_failure))

local cancelled, cancel_failure, cancelled_run = false, nil, nil
copas.addthread(function()
  local success, err = pcall(function()
    runtime.with_turn({ session_id = "gateway-cancel-test" }, { source = "gateway" }, function(run)
      cancelled_run = run.runId
      assert(approvals.ask_tool("Exec", "dangerous command") == "cancel")
    end)
  end)
  if not success then cancel_failure = err end
  cancelled = true
end)
copas.addthread(function()
  copas.sleep(0.05)
  local active = assert(runtime.active_run())
  assert(runtime.cancel(active.runId))
end)
while not cancelled do copas.step() end
assert(not cancel_failure, tostring(cancel_failure))
assert(runtime.get_run(cancelled_run).status == "cancelled")
assert(approvals.pending_count() == 0)

local approval_store = require("agent.gateway.approvals.store")
local expiry_run = assert(runtime.begin({ session_id = "gateway-approval-expiry" }, { source = "gateway" }))
local expired = assert(approval_store.create(expiry_run, { toolName = "Expired", command = "test" }, 0))
local accepted, expired_error = approval_store.decide(expiry_run.sessionId, expired.approvalId, "once")
assert(not accepted and expired_error.code == "approval_expired", "expired approvals cannot be accepted")
assert(#approval_store.pending_for(expiry_run.sessionId) == 0, "expired approvals are not exposed as pending")
assert(runtime.finish(expiry_run, { status = "completed" }))
print("gateway_approval_spec: OK")
