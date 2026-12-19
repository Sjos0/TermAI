package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local ok, copas = pcall(require, "copas")
local socket_ok, socket = pcall(require, "socket")
if not ok or not socket_ok then
  print("copas_api_sync_spec: SKIP (optional Gateway dependencies unavailable)")
  return
end
local utils = require("agent.api.utils")
local bearer = assert(utils.build_headers({ api_key = "test-secret", auth_style = "bearer" }))
assert(bearer.Authorization == "Bearer test-secret", "bearer API key is mapped to HTTP header")
local google = assert(utils.build_headers({ api_key = "google-secret", auth_style = "x-goog-api-key" }))
assert(google["x-goog-api-key"] == "google-secret", "Google API key header is preserved")
local invalid = utils.build_headers({ api_key = "bad\r\nInjected: yes", auth_style = "bearer" })
assert(invalid == nil, "header injection is rejected")

utils.get_req_cfg = function()
  return { max_retries = 1, timeout = 5, idle_timeout = 5, request_mode = "stream" }
end
utils.ensure_tokens = function(ctx) ctx.tokens = ctx.tokens or 0 end
utils.estimate_tokens = function() return 9 end
utils.strip_thinking_tags = function(value) return value end
utils.wait_time = function() return 0 end
package.loaded["agent.api.utils"] = utils
package.preload["agent.api.payload"] = function()
  return { build_payload = function(ctx, input, role)
    if input ~= nil then ctx.msgs[#ctx.msgs + 1] = { role = role or "user", content = input } end
    return '{"messages":[]}'
  end }
end
package.preload["agent.api.request_stream.error_log"] = function()
  return { should_retry = function() return false end, record = function() end }
end
package.preload["agent.api.request_stream.streamer.key_rotation"] = function()
  return { record = function() end, endpoint_label = function() return "mock-provider" end,
    rotate = function() return false end }
end
package.preload["agent.api.usage"] = function()
  return { add = function(_, usage) return usage end }
end
package.preload["models"] = function() return {} end
local sync = require("agent.api.request_sync")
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
  captured.authorization = headers.authorization
  captured.content_length = tonumber(headers["content-length"])
  if captured.content_length then conn:receive(captured.content_length) end
  local body = '{"choices":[{"message":{"content":"model answer"}}],"usage":{"total_tokens":12}}'
  conn:send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: "
    .. #body .. "\r\nConnection: close\r\n\r\n" .. body)
  conn:close()
end)
local original_popen = io.popen
io.popen = function() error("headless request must not invoke curl") end
local finished, failure = false, nil
copas.addthread(function()
  local success, err = pcall(function()
    local ctx = {
      gateway_headless = true, msgs = {}, tokens = 0,
      active = { endpoint = "http://127.0.0.1:" .. port .. "/chat", api_key = "test-secret",
        auth_style = "bearer", api_key_count = 1, api_key_index = 1 },
    }
    local response = sync.pensar_sync(ctx, "hello")
    assert(response == "model answer", "Copas sync transport returns assistant content")
    assert(#ctx.msgs == 2 and ctx.msgs[1].content == "hello" and ctx.msgs[2].content == "model answer",
      "headless sync path persists one user and one assistant message")
    assert(ctx.tokens == 12, "provider usage is preserved")
  end)
  if not success then failure = err end
  finished = true
  server:close()
end)
while not finished do copas.step() end
io.popen = original_popen
assert(not failure, tostring(failure))
assert(captured.authorization == "Bearer test-secret", "Copas request sends the configured authorization")
assert(captured.content_length and captured.content_length > 0, "Copas request sends a bounded body length")
print("copas_api_sync_spec: OK")
