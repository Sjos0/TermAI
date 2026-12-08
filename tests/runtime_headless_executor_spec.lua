package.path = "./?.lua;./?/init.lua;" .. package.path

local previous_sink = { token = function() end }
local stream = {}
stream.get_sink = function() return previous_sink end
stream.set_sink = function(value) stream.current_sink = value end
package.preload["ui.stream"] = function() return stream end
local ui_calls = { user = 0, footer = 0 }
package.preload["ui"] = function()
  return {
    user_msg = function() ui_calls.user = ui_calls.user + 1 end,
    footer = function() ui_calls.footer = ui_calls.footer + 1 end,
  }
end
package.preload["agent.runtime"] = function()
  return { with_turn = function(ctx, opts, callback) return callback() end }
end
package.preload["agent.api"] = function() return { CURL_TIMEOUT = 30 } end
package.preload["agent.loop"] = function()
  return { rodar = function(ctx)
    assert(ctx.gateway_headless == true, "headless flag is set during the run")
    stream.current_sink.token("remote answer")
    return "remote answer", 1, nil, false, true, "private reasoning"
  end }
end
package.preload["agent.harness"] = function()
  return { depois_do_turno = function() end }
end
package.preload["agent.main_loop.timestamp"] = function()
  return { capture = function() return "2026-12-07 12:00:00" end,
    to_hhmm = function() return "12:00" end }
end
package.preload["agent.main_loop.persistence"] = function()
  return { adjust_before = function(_, before) return before end,
    save_exchange = function() return true end }
end
package.preload["agent.main_loop.overflow_handler"] = function()
  return { handle = function() error("overflow not expected") end }
end

local executor = require("agent.main_loop.turn_executor")
local ctx = { msgs = {}, tokens = 0, active = { context_window = 100 } }
local result = executor.run(ctx, "hello", 1, { headless = true, silent = true })
assert(result.response == "remote answer", "headless turn returns the model response")
assert(ui_calls.user == 0 and ui_calls.footer == 0, "headless turns do not render TUI")
assert(stream.current_sink == previous_sink, "previous stream sink is restored")
assert(ctx.gateway_headless == nil, "headless flag is restored after the turn")

print("runtime_headless_executor_spec: OK")
