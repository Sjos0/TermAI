package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local ok, copas = pcall(require, "copas")
local socket_ok, socket = pcall(require, "socket")
if not ok or not socket_ok or not pcall(require, "ssl") then
  print("copas_api_stream_spec: SKIP (optional Gateway dependencies unavailable)")
  return
end
local json = require("json")
local utils = require("agent.api.utils")
utils.get_req_cfg = function(ctx)
  return { request_mode = ctx.active.request_mode or "stream", max_retries = 1, timeout = 5, idle_timeout = 5 }
end
utils.ensure_tokens = function(ctx) ctx.tokens = ctx.tokens or 0 end
utils.is_overflow_error = function() return false end

local full, reasoning, confirms = "", "", 0
local ui = {
  stream_start = function() full, reasoning = "", "" end,
  stream_confirm = function() confirms = confirms + 1 end,
  stream_token = function(value) full = full .. value end,
  stream_reasoning = function(value) reasoning = reasoning .. value end,
  stream_end = function() return full, reasoning end,
}
local thinking = {
  reset = function() end,
  feed = function(value, _, token) token(value) end,
  flush = function() end,
}
local tool_parser = {
  feed = function() end, filter = function() return {} end,
  parse = function() return nil end, raw = function() return nil end,
}
local tokens = { process_tokens = function() return true, true end }
local errors = { should_retry = function() return false end,
  extract_from_body = function(body) return body end, record = function() end }
local payload = { build_payload = function(ctx, input, role)
  if input ~= nil then ctx.msgs[#ctx.msgs + 1] = { role = role or "user", content = input } end
  return '{"stream":true}'
end }
local sync = { pensar_sync = function(ctx, input, role)
  assert(#ctx.msgs == 0, "buffer fallback removes the pre-appended user message")
  ctx.msgs[#ctx.msgs + 1] = { role = role or "user", content = input }
  ctx.msgs[#ctx.msgs + 1] = { role = "assistant", content = "buffer answer" }
  return "buffer answer", "", nil
end }
package.preload["models"] = function() return {} end
package.preload["agent.api.request_stream.streamer.fallback"] = function()
  return function() return { tentar_fallbacks = function() return nil end,
    falha_final = function() return "fallback failed" end } end
end
package.preload["agent.api.request_stream.streamer.key_rotation"] = function()
  return { record = function() end, rotate = function() return false end,
    handle_sync_result = function(_, _, _, response, _, why, calls)
      return response, false, true, why, calls
    end,
    redact_secret = function(_, _, value) return value end,
    endpoint_label = function() return "mock-provider" end }
end
package.preload["agent.api.request_stream.streamer.key_attempts"] = function()
  return { begin = function() end, start_key = function() end, start_attempt = function() end,
    end_key = function() end, finish = function() end }
end
local streamer = {}
require("agent.api.request_stream.streamer.parte_1")(streamer, {
  json = json, ui = ui, thinking_parser = thinking, utils = utils,
  payload_mod = payload, sync_mod = sync, tool_parser = tool_parser,
  recovery = {}, tokens_mod = tokens, error_log = errors,
})

local server = assert(socket.bind("127.0.0.1", 0))
local _, port = server:getsockname()
local captured = {}
copas.addserver(server, function(raw)
  local conn = copas.wrap(raw)
  conn:receive("*l")
  local headers = {}
  repeat
    local line = conn:receive("*l")
    if line and line ~= "" then
      local name, value = line:match("^([^:]+):%s*(.*)$")
      if name then headers[name:lower()] = value end
    end
  until not line or line == ""
  captured.accept, captured.auth = headers.accept, headers.authorization
  local events = {
    "data: " .. json.encode({ choices = {{ delta = { content = "stream answer" }}}}) .. "\n\n",
    "data: " .. json.encode({ choices = {{ delta = { reasoning = "private reasoning" }}}}) .. "\n\n",
    "data: [DONE]\n\n",
  }
  local body = table.concat(events)
  conn:send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: "
    .. #body .. "\r\nConnection: close\r\n\r\n")
  for _, event in ipairs(events) do conn:send(event); copas.sleep(0.01) end
  conn:close()
end)
local original_popen = io.popen
io.popen = function() error("headless stream must not invoke curl") end
local finished, failure = false, nil
copas.addthread(function()
  local success, err = pcall(function()
    local ctx = {
      gateway_headless = true, msgs = {}, tokens = 0,
      active = { endpoint = "http://127.0.0.1:" .. port .. "/chat", api_key = "stream-secret",
        auth_style = "bearer", api_key_count = 1, api_key_index = 1 },
    }
    local response, overflow, complete, why = streamer.pensar_stream(ctx, "hello")
    assert(response == "stream answer" and not overflow and complete,
      "Copas SSE response is parsed and finalized")
    assert(why == "private reasoning", "reasoning remains separate from message content")
    assert(#ctx.msgs == 2 and ctx.msgs[1].content == "hello" and ctx.msgs[2].content == "stream answer",
      "stream turn persists exactly one user and assistant message")
    assert(confirms == 1, "stream confirms once")
  end)
  if not success then failure = err end
  finished = true
  server:close()
end)
while not finished do copas.step() end
io.popen = original_popen
assert(not failure, tostring(failure))
assert(captured.accept == "text/event-stream", "streaming request advertises SSE")
assert(captured.auth == "Bearer stream-secret", "streaming request sends provider auth")

local buffer_ctx = { gateway_headless = true, msgs = {}, tokens = 0,
  active = { request_mode = "buffer", api_key_count = 1, api_key_index = 1 } }
local buffer_response, buffer_overflow, buffer_complete = streamer.pensar_stream(buffer_ctx, "buffer input")
assert(buffer_response == "buffer answer" and not buffer_overflow and buffer_complete,
  "buffer mode delegates to the asynchronous sync transport")
assert(#buffer_ctx.msgs == 2 and buffer_ctx.msgs[1].content == "buffer input",
  "buffer mode does not duplicate the user message")
print("copas_api_stream_spec: OK")
