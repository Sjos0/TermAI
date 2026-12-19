-- agent/runtime/facade.lua — API semântica transport-neutral do runtime.
local runtime = require("agent.runtime")
local session = require("session")
local turn_executor = require("agent.main_loop.turn_executor")
local M = {}

local function session_dto(item)
  return {
    id = item.id, messageCount = item.msg_count or 0,
    tokens = item.tokens or 0, compactionCount = item.compaction_count or 0,
    lastActivity = item.last_activity or "", lastReset = item.last_reset,
    model = item.model, active = item.is_active == true,
  }
end

local function current_session_dto()
  local item = session.status()
  if not item then return nil end
  return {
    id = item.id, createdAt = item.created_at, updatedAt = item.updated_at,
    lastActivity = item.last_activity, messageCount = item.msg_count or 0,
    tokens = item.total_tokens or 0, compactionCount = item.compaction_count or 0,
    model = item.model,
  }
end

function M.capabilities()
  return {
    protocolVersion = 1,
    runtimeGeneration = runtime.events.generation(),
    sessions = { list = true, current = true, create = false, select = false, reset = false, delete = false },
    runs = { start = true, cancel = true, receipts = true, concurrent = false },
    events = { replay = true, subscribe = true, snapshot = true },
    approvals = { decisions = false },
  }
end

function M.list_sessions()
  local result = {}
  for _, item in ipairs(session.list()) do result[#result + 1] = session_dto(item) end
  return result
end

function M.snapshot(session_id)
  local current = current_session_dto()
  if session_id and (not current or current.id ~= session_id) then
    return nil, { code = "session_context_unavailable" }
  end
  local active = runtime.active_run()
  if active and session_id and active.sessionId ~= session_id then active = nil end
  local recent = {}
  for _, run in ipairs(runtime.recent_runs()) do
    if not session_id or run.sessionId == session_id then recent[#recent + 1] = run end
  end
  return {
    protocolVersion = 1, runtimeGeneration = runtime.events.generation(),
    eventCursor = runtime.events.cursor(), currentSession = current,
    sessions = M.list_sessions(), activeRun = active, recentRuns = recent,
  }
end

function M.events_since(cursor, session_id)
  local items, err = runtime.events.since(cursor)
  if not items then return nil, { code = err, snapshotRequired = true } end
  if session_id then
    local filtered = {}
    for _, event in ipairs(items) do
      if event.sessionId == session_id then filtered[#filtered + 1] = event end
    end
    items = filtered
  end
  return { events = items, cursor = runtime.events.cursor() }
end

function M.subscribe(session_id, callback)
  if type(session_id) == "function" then callback, session_id = session_id, nil end
  if type(callback) ~= "function" then return nil end
  return runtime.events.subscribe(function(event)
    if not session_id or event.sessionId == session_id then callback(event) end
  end)
end

function M.unsubscribe(listener_id)
  return runtime.events.unsubscribe(listener_id)
end

function M.get_run(session_id, run_id)
  local run = runtime.get_run(run_id)
  if not run or run.sessionId ~= session_id then return nil, { code = "run_not_found" } end
  return run
end

function M.run_turn(ctx, input, opts)
  local options = {}
  for key, value in pairs(opts or {}) do options[key] = value end
  options.headless, options.silent = true, true
  options.source = options.source or "remote"
  return turn_executor.run(ctx, input, options.flushMsgsStart, options)
end

-- Reserve the run synchronously so the HTTP receipt contains its stable runId.
function M.start_turn(ctx, input, opts)
  opts = opts or {}
  local run, err = runtime.begin(ctx, { source = opts.source or "remote" })
  if not run then return nil, err end

  local copas_ok, copas = pcall(require, "copas")
  if not copas_ok or type(copas.addthread) ~= "function" then
    runtime.finish(run, { status = "failed", errorCode = "dispatcher_unavailable" })
    return nil, { code = "dispatcher_unavailable" }
  end

  local scheduled, schedule_error = pcall(copas.addthread, function()
    local options = {}
    for key, value in pairs(opts) do options[key] = value end
    options.headless, options.silent = true, true
    options.source, options.runtime_run = run.source, run
    options.on_complete = nil
    local ok, result, run_error = pcall(turn_executor.run, ctx, input, options.flushMsgsStart, options)
    local active = runtime.active_run()
    if active and active.runId == run.runId then
      runtime.finish(run, {
        status = "failed",
        errorCode = not ok and "runtime_error" or (run_error and run_error.code or "turn_not_executed"),
      })
    end
    if type(opts.on_complete) == "function" then
      pcall(opts.on_complete, ok and result or nil, ok and run_error or result)
    end
  end)
  if not scheduled then
    runtime.finish(run, { status = "failed", errorCode = "dispatcher_rejected" })
    return nil, { code = "dispatcher_rejected", detail = tostring(schedule_error) }
  end
  return runtime.get_run(run.runId)
end

function M.cancel_run(session_id, run_id)
  local active = runtime.active_run()
  if not active or active.sessionId ~= session_id or active.runId ~= run_id then
    return nil, { code = "run_not_found" }
  end
  return runtime.cancel(run_id)
end

return M
