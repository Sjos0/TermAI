-- agent/runtime/scheduler.lua — Serialização de turnos e recibos em um runtime.
local events = require("agent.runtime.events")
local M = { events = events }

local active, recent, order = nil, {}, {}
local sequence, MAX_RECENT = 0, 100

local function now()
  return os.date("!%Y-%m-%dT%H:%M:%SZ")
end

local function wall_time()
  local ok, socket = pcall(require, "socket")
  if ok and type(socket.gettime) == "function" then return socket.gettime() end
  return os.time()
end

local function public_run(run)
  if not run then return nil end
  return {
    runId = run.runId, sessionId = run.sessionId, source = run.source,
    status = run.status, createdAt = run.createdAt, startedAt = run.startedAt,
    completedAt = run.completedAt, elapsedMs = run.elapsedMs,
    tokens = run.tokens, streamComplete = run.streamComplete,
    errorCode = run.errorCode, cancelRequested = run.cancelRequested == true,
  }
end

function M.begin(ctx, opts)
  opts = opts or {}
  local session_id = (ctx and ctx.session_id) or require("session").current()
  if active then
    local code = active.sessionId == session_id and "session_busy" or "runtime_busy"
    return nil, { code = code, activeRunId = active.runId }
  end
  sequence = sequence + 1
  local run = {
    runId = events.generation() .. "-run-" .. tostring(sequence),
    sessionId = session_id, source = opts.source or "local",
    status = "queued", createdAt = now(), ctx = ctx, startedClock = wall_time(),
  }
  active = run
  if ctx then
    ctx.session_id, ctx.run_id = session_id, run.runId
    ctx.run_source, ctx.cancel_requested = run.source, false
  end
  events.publish("run.queued", session_id, run.runId, { source = run.source })
  return run
end

function M.start(run)
  if active ~= run then return false, "run_not_active" end
  if run.cancelRequested then return false, "cancelled" end
  run.status, run.startedAt = "running", now()
  events.publish("run.started", run.sessionId, run.runId, { source = run.source })
  return true
end

function M.finish(run, result)
  if active ~= run then return false end
  result = result or {}
  local cancelled = run.cancelRequested or (run.ctx and run.ctx.cancel_requested)
  local status = cancelled and "cancelled" or result.status
    or (result.errorCode and "failed") or "completed"
  run.status, run.completedAt = status, now()
  run.elapsedMs = math.max(0, math.floor((wall_time() - run.startedClock) * 1000))
  run.tokens, run.streamComplete, run.errorCode = result.tokens, result.streamComplete, result.errorCode
  local receipt = public_run(run)
  recent[run.runId], order[#order + 1] = receipt, run.runId
  if #order > MAX_RECENT then recent[table.remove(order, 1)] = nil end
  local event_type = status == "cancelled" and "run.cancelled"
    or status == "failed" and "run.failed" or "run.completed"
  events.publish(event_type, run.sessionId, run.runId, receipt)
  if run.ctx then
    run.ctx.run_id, run.ctx.run_source, run.ctx.cancel_requested = nil, nil, nil
  end
  active = nil
  return true
end

local function observe_stream(run)
  local ok, stream = pcall(require, "ui.stream")
  if not ok or type(stream.add_observer) ~= "function" then return nil end
  local observer_id = stream.add_observer(function(event_type, payload)
    events.publish(event_type, run.sessionId, run.runId, payload)
  end)
  if not observer_id then return nil end
  return stream, observer_id
end

function M.execute(run, callback)
  local started, start_error = M.start(run)
  if not started then
    M.finish(run, { status = "cancelled" })
    return nil, { code = start_error or "cancelled" }
  end
  local stream, observer_id = observe_stream(run)
  local ok, result = pcall(callback, run)
  if stream then pcall(stream.remove_observer, observer_id) end
  if not ok then
    M.finish(run, { status = "failed", errorCode = "runtime_error" })
    return nil, { code = "runtime_error", message = tostring(result) }
  end
  M.finish(run, type(result) == "table" and result or {})
  return result
end

function M.with_turn(ctx, opts, callback)
  local run, err = M.begin(ctx, opts)
  if not run then return nil, err end
  return M.execute(run, callback)
end

function M.cancel(run_id)
  if not active or active.runId ~= run_id then return nil, { code = "run_not_found" } end
  if active.status ~= "queued" and active.status ~= "running" then
    return nil, { code = "run_not_cancellable" }
  end
  active.cancelRequested = true
  if active.ctx then active.ctx.cancel_requested = true end
  events.publish("run.cancel_requested", active.sessionId, active.runId, {})
  return true
end

function M.active_run()
  return public_run(active)
end

function M.get_run(run_id)
  if active and active.runId == run_id then return public_run(active) end
  return public_run(recent[run_id])
end

function M.recent_runs()
  local result = {}
  for _, run_id in ipairs(order) do
    if recent[run_id] then result[#result + 1] = public_run(recent[run_id]) end
  end
  return result
end

return M
