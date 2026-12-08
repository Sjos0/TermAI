local M = {}
local response = require("agent.gateway.http.response")
local limits = require("agent.gateway.http.limits")

local function event_cursor(event)
  return tostring(event.generation or "") .. ":" .. tostring(event.sequence or "")
end

local function send_sse(conn, json, event_name, data, cursor)
  local encoded = response.json_encode(json, data)
  if not encoded then return false end
  local payload = ""
  if cursor then payload = payload .. "id: " .. cursor .. "\n" end
  if event_name then payload = payload .. "event: " .. event_name .. "\n" end
  payload = payload .. "data: " .. encoded .. "\n\n"
  return response.send_raw(conn, payload)
end

function M.stream_events(conn, request, modules, facade, session_id)
  local copas, json = modules.copas, modules.json
  local cursor = request.headers["last-event-id"] or request.query.cursor
  local queued, overflow = {}, false
  local listener_id = facade.subscribe(session_id, function(event)
    if #queued >= limits.MAX_SSE_BUFFER then overflow = true; return end
    queued[#queued + 1] = event
  end)
  if not listener_id then return false end

  local connected = response.send_raw(conn,
    "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\n"
    .. "Cache-Control: no-cache, no-store\r\nConnection: close\r\n"
    .. "X-Accel-Buffering: no\r\n\r\n: connected\n\n")
  if not connected then facade.unsubscribe(listener_id); return false end

  local last_sequence = tonumber((cursor or ""):match(":(%d+)$")) or 0
  if cursor then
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
  else
    local snapshot = facade.snapshot(session_id)
    if not send_sse(conn, json, "snapshot", snapshot, snapshot and snapshot.eventCursor) then
      facade.unsubscribe(listener_id); return false
    end
    last_sequence = tonumber(((snapshot and snapshot.eventCursor) or ""):match(":(%d+)$")) or 0
  end

  local last_heartbeat = os.time()
  while modules.running() do
    if overflow then
      send_sse(conn, json, "stream.reset", { reason = "subscriber_overflow" })
      break
    end
    local batch = queued
    queued = {}
    local had_events = false
    for index = 1, #batch do
      local event = batch[index]
      if (event.sequence or 0) > last_sequence then
        if not send_sse(conn, json, event.type, event, event_cursor(event)) then
          facade.unsubscribe(listener_id); return false
        end
        last_sequence = event.sequence or last_sequence
      end
      had_events = true
    end
    if os.time() - last_heartbeat >= limits.HEARTBEAT_SECONDS then
      if not response.send_raw(conn, ": keepalive\n\n") then break end
      last_heartbeat = os.time()
    end
    copas.sleep(had_events and 0 or 1)
  end
  facade.unsubscribe(listener_id)
  return true
end

return M
