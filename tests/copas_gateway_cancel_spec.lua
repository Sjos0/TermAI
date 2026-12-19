package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local ok, copas = pcall(require, "copas")
local socket_ok, socket = pcall(require, "socket")
if not ok or not socket_ok or not pcall(require, "ssl") then
  print("copas_gateway_cancel_spec: SKIP (optional Gateway dependencies unavailable)")
  return
end
package.preload["ui.stream"] = function()
  return { add_observer = function() return 1 end, remove_observer = function() end }
end
local runtime = require("agent.runtime")
local client = require("agent.api.copas_http")
local provider = assert(socket.bind("127.0.0.1", 0))
local _, provider_port = provider:getsockname()
local control = assert(socket.bind("127.0.0.1", 0))
local _, control_port = control:getsockname()
local provider_done, cancel_handled, cancel_before_provider = false, false, false

copas.addserver(provider, function(raw)
  local conn = copas.wrap(raw)
  conn:receive("*l")
  repeat local line = conn:receive("*l") until not line or line == ""
  copas.sleep(0.25)
  local body = "provider-response"
  conn:send("HTTP/1.1 200 OK\r\nContent-Length: " .. #body
    .. "\r\nConnection: close\r\n\r\n" .. body)
  conn:close()
end)
copas.addserver(control, function(raw)
  local conn = copas.wrap(raw)
  conn:receive("*l")
  repeat local line = conn:receive("*l") until not line or line == ""
  local active = runtime.active_run()
  assert(active and runtime.cancel(active.runId), "cancel endpoint reaches the active run")
  cancel_handled, cancel_before_provider = true, not provider_done
  local body = "cancel accepted"
  conn:send("HTTP/1.1 200 OK\r\nContent-Length: " .. #body
    .. "\r\nConnection: close\r\n\r\n" .. body)
  conn:close()
end)

local ctx = { session_id = "session-a" }
local run_id, turn_done, cancel_client_done, failure
copas.addthread(function()
  local success, err = pcall(function()
    local result = runtime.with_turn(ctx, { source = "gateway" }, function(run)
      run_id = run.runId
      local response = assert(client.request("http://127.0.0.1:" .. provider_port .. "/chat", {}, "{}",
        { sink = function() return 1 end, timeout = 5 }))
      provider_done = true
      return { status = "completed", httpStatus = response.status }
    end)
    assert(result and result.httpStatus == 200, "provider request completes after yielding")
  end)
  if not success then failure = err end
  turn_done = true
end)
copas.addthread(function()
  copas.sleep(0.05)
  local response = client.request("http://127.0.0.1:" .. control_port .. "/cancel", {}, nil)
  assert(response and response.status == 200, "cancel HTTP request is serviced concurrently")
  cancel_client_done = true
end)
while not (turn_done and cancel_client_done) do copas.step() end
provider:close(); control:close()
assert(not failure, tostring(failure))
assert(cancel_handled and cancel_before_provider,
  "Gateway accepts cancellation before the in-flight provider request completes")
assert(runtime.get_run(run_id).status == "cancelled",
  "scheduler preserves cancellation over a late completed response")
print("copas_gateway_cancel_spec: OK")
