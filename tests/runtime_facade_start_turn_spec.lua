package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

local runtime = require("agent.runtime")
package.loaded["copas"] = {
  addthread = function(callback) callback() end,
}
package.loaded["ui.stream"] = {
  add_observer = function() return "observer-1" end,
  remove_observer = function() return true end,
}
package.loaded["agent.main_loop.turn_executor"] = {
  run = function(ctx, input, _, opts)
    assert(input == "remote prompt")
    assert(opts.source == "gateway" and opts.headless and opts.silent)
    assert(opts.runtime_run and opts.runtime_run.runId)
    return runtime.execute(opts.runtime_run, function()
      return { status = "completed", tokens = 4, streamComplete = true }
    end)
  end,
}
package.loaded["agent.runtime.facade"] = nil
local facade = require("agent.runtime.facade")
local completed = false
local run = assert(facade.start_turn({ session_id = "session-facade" }, "remote prompt", {
  source = "gateway",
  on_complete = function(result) completed = result and result.status == "completed" end,
}))
assert(run.runId and run.sessionId == "session-facade", "run receipt includes stable identifiers")
assert(run.status == "completed", "synchronously scheduled test run completes")
assert(completed, "completion callback runs")
assert(runtime.active_run() == nil, "run is released after completion")
assert(facade.get_run("session-facade", run.runId).status == "completed", "receipt is queryable")
print("runtime_facade_start_turn_spec: OK")
