local M = {}
local response = require("agent.gateway.http.response")
local limits = require("agent.gateway.http.limits")

local function event_cursor(event)
  return event.cursor or event.eventId
end

local function send_sse(conn, json, event_name, data, cursor)
  local encoded = response.json_encode(json, data)
  if not encoded then return false end
  local payload = ""
  if cursor then payload = payload .. "id: " .. cursor .. "\n" end
  if event_name then payload = payload .. "event: " .. event_name .. "\n" end
  return response.send_raw(conn, payload .. "data: " .. encoded .. "\n\n")
end

local function turn_event(event, run, session_id)
  local kind, payload = event.type, event.payload or {}
  local data = { run_id = run.runId, session_id = session_id, timestamp = event.createdAt }
  if kind == "message.delta" or kind == "token" then
    data.token = payload.delta or payload.token or payload.text or ""
    return "token", data
  elseif kind:find("tool", 1, true) then
    data.type, data.payload = kind, payload
    return "tool", data
  elseif kind == "approval.requested" then
    data.approval_id, data.payload = payload.approvalId, payload
    return "approval_request", data
  elseif kind == "run.completed" or kind == "run.cancelled" then
    data.status = kind == "run.completed" and "completed" or "cancelled"
    return "done", data, true
  elseif kind == "run.failed" then
    data.code = payload.errorCode or "runtime_error"
    return "error", data, true
  end
end

function M.stream_events(conn, request, modules, facade, session_id, options)
  local copas, json = modules.copas, modules.json
  local opts, run = options or {}, nil
  local cursor = request.headers["last-event-id"] or (request.query and request.query.cursor)
  local queued, overflow = {}, false
  local listener_id = facade.subscribe(session_id, function(event)
    if #queued >= limits.MAX_SSE_BUFFER then overflow = true; return end
    queued[#queued + 1] = event
  end)
  if not listener_id then return nil, { code = "stream_subscribe_failed" } end
  if opts.start_turn then
    local ok, started, err = pcall(opts.start_turn)
    if not ok or not started then
      facade.unsubscribe(listener_id)
      return nil, ok and err or { code = "turn_start_failed" }
    end
    run = started
  end
  local connected = response.send_raw(conn,
    "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\n"
    .. "Cache-Control: no-cache, no-store\r\nConnection: close\r\n"
    .. "X-Accel-Buffering: no\r\n\r\n: connected\n\n")
  if not connected then facade.unsubscribe(listener_id); return false end

  local last_sequence = tonumber((cursor or ""):match(":(%d+)$")) or 0
  if not run and cursor then
    local replay = facade.events_since(cursor, session_id)
    if replay then
      for _, event in ipairs(replay.events or {}) do
        if (event.sequence or 0) > last_sequence then
          if not send_sse(conn, json, event.type, event, event_cursor(event)) then
            facade.unsubscribe(listener_id); return false
          end
          last_sequence = event.sequence or last_sequence
        end
      end
    else
      local snapshot = facade.snapshot(session_id)
      if not send_sse(conn, json, "snapshot.required", {
        reason = "cursor_expired", snapshot = snapshot,
      }, snapshot and snapshot.eventCursor) then
        facade.unsubscribe(listener_id); return false
      end
      last_sequence = tonumber(((snapshot and snapshot.eventCursor) or ""):match(":(%d+)$")) or last_sequence
    end
  elseif not run then
    local snapshot = facade.snapshot(session_id)
    if not send_sse(conn, json, "snapshot", snapshot, snapshot and snapshot.eventCursor) then
      facade.unsubscribe(listener_id); return false
    end
    last_sequence = tonumber(((snapshot and snapshot.eventCursor) or ""):match(":(%d+)$")) or 0
  end

  local last_heartbeat, terminal = os.time(), false
  while modules.running() and not terminal do
    if overflow then
      send_sse(conn, json, run and "error" or "stream.reset",
        run and { run_id = run.runId, code = "stream_overflow" } or { reason = "subscriber_overflow" })
      break
    end
    local batch = queued
    queued = {}
    local had_events = #batch > 0
    for _, event in ipairs(batch) do
      if run then
        if event.runId == run.runId and type(event.type) == "string" then
          local name, data, done = turn_event(event, run, session_id)
          if name and not send_sse(conn, json, name, data, event_cursor(event)) then
            facade.unsubscribe(listener_id); return false
          end
          terminal = done or false
        end
      elseif (event.sequence or 0) > last_sequence then
        if not send_sse(conn, json, event.type, event, event_cursor(event)) then
          facade.unsubscribe(listener_id); return false
        end
        last_sequence = event.sequence or last_sequence
      end
      if terminal then break end
    end
    if run then
      local current = facade.get_run(session_id, run.runId)
      if current and (current.status == "completed" or current.status == "failed"
          or current.status == "cancelled") and #queued == 0 then terminal = true end
    end
    if os.time() - last_heartbeat >= limits.HEARTBEAT_SECONDS then
      if not response.send_raw(conn, ": keepalive\n\n") then break end
      last_heartbeat = os.time()
    end
    if not terminal then copas.sleep(run and 0.05 or (had_events and 0 or 1)) end
  end
  facade.unsubscribe(listener_id)
  return true
end

return M
