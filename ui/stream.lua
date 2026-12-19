-- stream.lua — Fachada + API pública de streaming do reasoning do modelo.
-- Observers recebem metadados/deltas sem substituir o sink visual existente.
local N = require("ui.stream.nucleo")
local M = {}
local observers, next_observer = {}, 0
local thinking_started = false

function M.set_sink(custom) N.ESTADO.sink = custom end
function M.get_sink() return N.ESTADO.sink end

function M.add_observer(callback)
  if type(callback) ~= "function" then return nil end
  next_observer = next_observer + 1
  observers[next_observer] = callback
  return next_observer
end

function M.remove_observer(observer_id)
  observers[observer_id] = nil
end

local function notify(event_type, payload)
  for _, callback in pairs(observers) do
    pcall(callback, event_type, payload or {})
  end
end

require("ui.stream.fluxo_raciocinio")(M, N)
require("ui.stream.fluxo")(M, N)

local stream_start = M.stream_start
M.stream_start = function(...)
  thinking_started = false
  local result = stream_start(...)
  notify("stream.started")
  return result
end

local stream_reasoning = M.stream_reasoning
M.stream_reasoning = function(token)
  local result = stream_reasoning(token)
  if not thinking_started then
    thinking_started = true
    notify("thinking.started")
  end
  return result
end

local stream_token = M.stream_token
M.stream_token = function(token)
  local result = stream_token(token)
  if type(token) == "string" and #token > 0 then
    notify("message.delta", { delta = token })
  end
  return result
end

local stream_end = M.stream_end
M.stream_end = function(...)
  local result = table.pack(stream_end(...))
  if thinking_started then notify("thinking.ended") end
  notify("stream.ended")
  return table.unpack(result, 1, result.n)
end

return M
