package.path = "./?.lua;./?/init.lua;" .. package.path

local runtime = require("agent.runtime")
local events = runtime.events
local ctx = { session_id = "session-a" }
local stream_observer, removed_observer = nil, false
package.preload["ui.stream"] = function()
  return {
    add_observer = function(callback)
      stream_observer = callback
      return 17
    end,
    remove_observer = function(id)
      assert(id == 17, "the exact stream observer is removed")
      removed_observer = true
      stream_observer = nil
    end,
  }
end

local run, err = runtime.begin(ctx, { source = "test" })
assert(run and not err, "first run must reserve the runtime")
assert(ctx.run_id == run.runId, "run identity is exposed to the context")
assert(runtime.active_run().status == "queued", "reservation starts queued")

local same, same_error = runtime.begin({ session_id = "session-a" }, { source = "remote" })
assert(same == nil and same_error.code == "session_busy", "same-session overlap is rejected")

local other, other_error = runtime.begin({ session_id = "session-b" }, { source = "remote" })
assert(other == nil and other_error.code == "runtime_busy", "global context prevents cross-session overlap")

assert(runtime.start(run), "reserved run can start")
assert(runtime.cancel(run.runId), "active run can be cancelled")
assert(ctx.cancel_requested == true, "cancellation is cooperative through the context")
assert(runtime.finish(run, { tokens = 12, streamComplete = false }), "run can finish")
assert(runtime.active_run() == nil, "finished run releases the scheduler")
assert(ctx.run_id == nil and ctx.cancel_requested == nil, "run flags are cleared")

local receipt = runtime.get_run(run.runId)
assert(receipt and receipt.status == "cancelled", "cancelled run receipt is retained")
assert(receipt.tokens == 12, "run metadata is retained")

local cursor = events.cursor()
local result, run_error = runtime.with_turn(ctx, { source = "test" }, function()
  assert(type(stream_observer) == "function", "active turn subscribes to stream events")
  stream_observer("message.delta", { delta = "hello" })
  return { status = "completed", tokens = 7, streamComplete = true }
end)
assert(result and result.tokens == 7 and not run_error, "with_turn executes and records a run")
assert(removed_observer and stream_observer == nil, "stream observer is removed after the turn")
local replay = events.since(cursor)
local delta_event
for _, event in ipairs(replay or {}) do
  if event.type == "message.delta" then delta_event = event; break end
end
assert(delta_event and delta_event.sessionId == "session-a" and delta_event.runId,
  "stream events are correlated to their active session and run")

removed_observer = false
local failed, failed_error = runtime.with_turn(ctx, { source = "test" }, function()
  error("expected test failure")
end)
assert(failed == nil and failed_error.code == "runtime_error", "callback errors become typed failures")
assert(removed_observer, "stream observer is removed when a callback fails")
assert(runtime.active_run() == nil, "failed callbacks release the scheduler")

local cancelled_run_id
local cancelled = runtime.with_turn(ctx, { source = "test" }, function(run)
  cancelled_run_id = run.runId
  assert(runtime.cancel(run.runId), "active run accepts cancellation")
  return { status = "completed", tokens = 1 }
end)
assert(cancelled and runtime.get_run(cancelled_run_id).status == "cancelled",
  "cancellation takes precedence over a late completed result")

print("runtime_scheduler_spec: OK")
