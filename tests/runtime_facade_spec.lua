package.path = "./?.lua;./?/init.lua;" .. package.path

local listed = {
  { id = "session-a", msg_count = 3, tokens = 40, is_active = true },
  { id = "session-b", msg_count = 1, tokens = 9, is_active = false },
}
package.preload["session"] = function()
  return {
    list = function() return listed end,
    status = function()
      return { id = "session-a", key = "must-not-leak", created_at = "today", msg_count = 3 }
    end,
  }
end
local delegated
package.preload["agent.main_loop.turn_executor"] = function()
  return { run = function(ctx, input, flush_index, opts)
    delegated = { ctx = ctx, input = input, flush_index = flush_index, opts = opts }
    return { status = "completed" }
  end }
end

local facade = require("agent.runtime.facade")
local capabilities = facade.capabilities()
assert(capabilities.protocolVersion == 1, "protocol version is explicit")
assert(capabilities.sessions.list and not capabilities.sessions.select,
  "only implemented session operations are advertised")
assert(not capabilities.approvals.decisions, "unsupported approval decisions are not advertised")

local sessions = facade.list_sessions()
assert(#sessions == 2 and sessions[1].id == "session-a" and sessions[1].active,
  "session list is mapped to stable DTOs")
local snapshot = facade.snapshot()
assert(snapshot.currentSession.id == "session-a", "snapshot contains current session")
assert(snapshot.currentSession.key == nil, "session secret key is never exposed")
assert(snapshot.runtimeGeneration and snapshot.eventCursor, "snapshot contains recovery identity")

local ctx, opts = { session_id = "session-a" }, { flushMsgsStart = 4 }
local result = facade.run_turn(ctx, "hello", opts)
assert(result.status == "completed", "facade delegates turn execution")
assert(delegated.ctx == ctx and delegated.input == "hello" and delegated.flush_index == 4,
  "facade passes explicit turn context")
assert(delegated.opts.headless and delegated.opts.silent and delegated.opts.source == "remote",
  "remote turns always use headless mode")
assert(opts.headless == nil and opts.silent == nil, "caller options are not mutated")

local runtime = require("agent.runtime")
local cursor = runtime.events.cursor()
runtime.events.publish("test.session", "session-a", "run-a", {})
runtime.events.publish("test.session", "session-b", "run-b", {})
local page = facade.events_since(cursor, "session-a")
assert(page and #page.events == 1 and page.events[1].sessionId == "session-a",
  "event replay is scoped to the requested session")
assert(page.cursor == runtime.events.cursor(), "filtered replay still advances the global cursor")

local run = runtime.begin({ session_id = "session-a" }, { source = "test" })
assert(facade.get_run("session-b", run.runId) == nil, "run lookup rejects another session")
local denied, denied_error = facade.cancel_run("session-b", run.runId)
assert(denied == nil and denied_error.code == "run_not_found",
  "run cancellation rejects another session")
assert(facade.cancel_run("session-a", run.runId), "authorized session can cancel its run")
runtime.finish(run, { status = "completed" })
assert(runtime.get_run(run.runId).status == "cancelled", "cancelled state is preserved")

local invalid, err = facade.events_since("invalid", "session-a")
assert(invalid == nil and err.code == "invalid_cursor" and err.snapshotRequired,
  "invalid resume cursors require a snapshot")

print("runtime_facade_spec: OK")
