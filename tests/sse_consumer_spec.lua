package.path = "./?.lua;./?/init.lua;./lib/?.lua;./lib/?/init.lua;" .. package.path
local json = require("json")
local consumer_mod = require("agent.api.request_stream.streamer.sse_consumer")
local output, reasoning, confirmations, tool_deltas = "", "", 0, 0
local deps = {
  json = json,
  ui = {
    stream_confirm = function() confirmations = confirmations + 1 end,
    stream_reasoning = function(value) reasoning = reasoning .. value end,
    stream_token = function(value) output = output .. value end,
  },
  thinking_parser = { feed = function(value, _, token) token(value) end },
  tokens_mod = { process_tokens = function() return true, true end },
  tool_parser = { feed = function() tool_deltas = tool_deltas + 1 end },
}
local first = json.encode({ choices = {{ delta = { content = "hello" }}}})
local second = json.encode({ choices = {{ delta = { reasoning = "private" }}}})
local parser = consumer_mod.new({}, deps)
assert(parser:feed("data: " .. first:sub(1, 8)) == 1, "partial event chunk is buffered")
parser:feed(first:sub(9) .. "\r\ndata: " .. second .. "\n\ndata: [DO")
parser:feed("NE]\n")
local result = parser:finish()
assert(result.got_data and result.done_received, "SSE done marker survives chunk boundaries")
assert(output == "hello" and reasoning == "private", "content and reasoning deltas are separated")
assert(confirmations == 1, "stream confirmation occurs once")
assert(result.stream_fresh and #result.body > 0, "usage and bounded raw body are retained")

local failed = consumer_mod.new({}, deps)
failed:feed("data: " .. json.encode({ error = { message = "provider rejected" }}) .. "\n")
assert(failed:finish().error_reason == "provider rejected", "provider errors are captured")

local oversized = consumer_mod.new({}, deps)
local ok, err = oversized:feed("data: " .. string.rep("x", 70000))
assert(ok == nil and err == "stream_line_too_large", "unbounded SSE lines are rejected")

print("sse_consumer_spec: OK")
