-- agent/runtime/events.lua — Hub tipado, ordenado e retomável de eventos do runtime.
local M = {}

local function generation_id()
  local marker = tostring({})
  local suffix = marker:match("0x(%x+)") or tostring(math.floor(os.clock() * 1000000))
  return os.date("!%Y%m%d%H%M%S") .. "-" .. suffix
end

local function timestamp()
  return os.date("!%Y-%m-%dT%H:%M:%SZ")
end

local function copy_event(event)
  local payload = {}
  for key, value in pairs(event.payload or {}) do payload[key] = value end
  local copy = {}
  for key, value in pairs(event) do
    if key == "payload" then copy.payload = payload else copy[key] = value end
  end
  return copy
end

function M.new(opts)
  opts = opts or {}
  local generation = opts.generation or generation_id()
  local max_events = math.max(16, math.min(4096, opts.max_events or 512))
  local sequence, history, listeners, next_listener = 0, {}, {}, 0
  local hub = {}

  function hub:generation()
    return generation
  end

  function hub:cursor()
    return generation .. ":" .. tostring(sequence)
  end

  function hub:publish(event_type, session_id, run_id, payload)
    sequence = sequence + 1
    local cursor = generation .. ":" .. tostring(sequence)
    local event = {
      protocolVersion = 1,
      eventId = cursor,
      cursor = cursor,
      sequence = sequence,
      sessionId = session_id,
      runId = run_id,
      type = event_type,
      timestamp = timestamp(),
      payload = payload or {},
    }
    history[#history + 1] = event
    if #history > max_events then table.remove(history, 1) end
    for _, listener in pairs(listeners) do
      pcall(listener, copy_event(event))
    end
    return copy_event(event)
  end

  function hub:since(cursor)
    if type(cursor) ~= "string" then return nil, "invalid_cursor" end
    local event_generation, raw_sequence = cursor:match("^([%w%-]+):(%d+)$")
    if not event_generation then return nil, "invalid_cursor" end
    if event_generation ~= generation then return nil, "generation_mismatch" end
    local requested = tonumber(raw_sequence)
    local oldest = history[1] and history[1].sequence or (sequence + 1)
    if requested > sequence then return nil, "cursor_ahead" end
    if requested < oldest - 1 then return nil, "cursor_expired" end
    local result = {}
    for _, event in ipairs(history) do
      if event.sequence > requested then result[#result + 1] = copy_event(event) end
    end
    return result
  end

  function hub:subscribe(listener)
    if type(listener) ~= "function" then return nil end
    next_listener = next_listener + 1
    listeners[next_listener] = listener
    return next_listener
  end

  function hub:unsubscribe(listener_id)
    listeners[listener_id] = nil
  end

  function hub:latest_sequence()
    return sequence
  end

  return hub
end

local default = M.new()
M.publish = function(...) return default:publish(...) end
M.since = function(...) return default:since(...) end
M.subscribe = function(...) return default:subscribe(...) end
M.unsubscribe = function(...) return default:unsubscribe(...) end
M.cursor = function(...) return default:cursor(...) end
M.generation = function(...) return default:generation(...) end
M.latest_sequence = function(...) return default:latest_sequence(...) end

return M
