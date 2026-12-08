package.path = "./?.lua;./?/init.lua;" .. package.path

local stream_state = { sink = nil }
package.preload["ui.stream.nucleo"] = function()
  return { ESTADO = stream_state }
end
package.preload["ui.stream.fluxo_raciocinio"] = function()
  return function(module, state)
    module.stream_reasoning = function(token)
      if state.ESTADO.sink then return state.ESTADO.sink.reasoning(token) end
    end
  end
end
package.preload["ui.stream.fluxo"] = function()
  return function(module, state)
    module.stream_start = function()
      if state.ESTADO.sink then return state.ESTADO.sink.start() end
    end
    module.stream_confirm = function()
      if state.ESTADO.sink then return state.ESTADO.sink.confirm() end
    end
    module.stream_token = function(token)
      if state.ESTADO.sink then return state.ESTADO.sink.token(token) end
    end
    module.stream_end = function()
      if state.ESTADO.sink then return state.ESTADO.sink.finish() end
    end
  end
end

local stream = require("ui.stream")
local observed = {}
local previous_sink = stream.get_sink()
local observer_id = stream.add_observer(function(event_type, payload)
  observed[#observed + 1] = { type = event_type, payload = payload }
end)

stream.set_sink({
  start = function() end,
  confirm = function() end,
  reasoning = function() end,
  token = function() end,
  finish = function() return "answer", "private reasoning" end,
})

stream.stream_start()
stream.stream_reasoning("do not forward this text")
stream.stream_reasoning("or this text")
stream.stream_token("hello ")
stream.stream_token("world")
local answer, reasoning = stream.stream_end()

stream.remove_observer(observer_id)
stream.set_sink(previous_sink)

assert(answer == "answer" and reasoning == "private reasoning", "sink return values are preserved")
assert(observed[1].type == "stream.started", "stream start is observed")
assert(observed[2].type == "thinking.started", "thinking start is observed once")
assert(observed[3].type == "message.delta" and observed[3].payload.delta == "hello ", "content deltas are observed")
assert(observed[4].type == "message.delta" and observed[4].payload.delta == "world", "all content deltas are observed")
assert(observed[5].type == "thinking.ended" and observed[6].type == "stream.ended", "stream completion is observed")
for _, event in ipairs(observed) do
  assert(not tostring(event.payload.delta or ""):find("private reasoning", 1, true), "reasoning content must never be exposed")
end

print("stream_observer_spec: OK")
