package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

local registry = require("agent.hooks.approval_backend")
local previous_tool = function() return "previous-tool" end
local previous_bash = function() return true, "previous-bash" end
registry.set_tool_backend(previous_tool)
registry.set_bash_backend(previous_bash)

local gateway_tool = function() return "gateway-tool" end
local gateway_bash = function() return true, "gateway-bash" end
local approvals = {
  backends = function() return { tool = gateway_tool, bash = gateway_bash } end,
  expire_all = function() end,
}
local runtime = { active_run = function() return nil end }
local pairing = { expire_all = function() end }
local listener = { close = function() end }
local loop_should_fail = false
local copas = {
  handler = function(callback) return callback end,
  addserver = function() end,
  removeserver = function() end,
  loop = function()
    assert(registry.tool_backend() == gateway_tool, "Gateway tool approvals are active during the loop")
    assert(registry.bash_backend() == gateway_bash, "Gateway Bash approvals are active during the loop")
    if loop_should_fail then error("simulated dispatcher failure") end
  end,
}
local socket = { bind = function() return listener end }

package.loaded["agent.gateway.store"] = {}
package.loaded["agent.gateway.approvals"] = approvals
package.loaded["agent.gateway.pairing"] = pairing
package.loaded["agent.runtime.facade"] = {}
package.loaded["agent.runtime"] = runtime
package.loaded["json"] = {}

local server = require("agent.gateway.http.server")
local ok, err = server.start({
  host = "127.0.0.1", port = 8765, ctx = { session_id = "session-a" },
  modules = { socket = socket, copas = copas },
})
assert(ok == true and err == nil, "Gateway starts and shuts down cleanly")
assert(registry.tool_backend() == previous_tool, "previous tool approval handler is restored")
assert(registry.bash_backend() == previous_bash, "previous Bash approval handler is restored")

loop_should_fail = true
local started, start_error = server.start({
  host = "127.0.0.1", port = 8765, ctx = { session_id = "session-a" },
  modules = { socket = socket, copas = copas },
})
assert(not started and start_error.code == "gateway_loop_failed", "dispatcher failure is reported")
assert(registry.tool_backend() == previous_tool, "tool handler is restored after dispatcher failure")
assert(registry.bash_backend() == previous_bash, "Bash handler is restored after dispatcher failure")

registry.restore({})
print("gateway_approval_backend_lifecycle_spec: OK")
