package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local mode = require("tools.exec.permissions.mode")
local check = require("tools.exec.permissions.check")
mode.set_runtime("bypass")
assert(check.check("WriteFile", "x").allowed, "local bypass remains compatible")
local forced = check.check("WriteFile", "x", { force_approval = true })
assert(not forced.allowed and forced.reason == "ask", "Gateway forces an approval despite bypass")
assert(check.check("subagents_list", nil, { force_approval = true }).allowed,
  "read-only internal tools remain auto-approved")
local spawn = check.check("sessions_spawn", nil, { force_approval = true })
assert(not spawn.allowed and spawn.reason == "ask", "remote subagent creation requires approval")
local send = check.check("subagents_send", nil, { force_approval = true })
assert(not send.allowed and send.reason == "ask", "remote subagent messaging requires approval")
mode.set_runtime(nil)

package.loaded["agent.runtime"] = nil
package.preload["agent.runtime"] = function()
  return { active_run = function() return { source = "gateway" } end }
end
package.loaded["config"] = nil
package.preload["config"] = function()
  return { load = function() return { hooks = { yolo_mode = true } } end }
end
package.loaded["tools.exec.permissions"] = nil
package.preload["tools.exec.permissions"] = function()
  return {
    get_mode = function() return "bypass" end,
    check = function(_, _, opts)
      assert(opts and opts.force_approval == true)
      return { allowed = false, reason = "ask" }
    end,
  }
end
local backend = { handler = nil }
function backend.tool_backend() return backend.handler end
package.loaded["agent.hooks.approval_backend"] = backend
package.loaded["agent.hooks.permissions"] = { last_approval_type = nil }
package.loaded["agent.hooks.engine"] = nil
local engine = require("agent.hooks.engine")
local allowed, reason = engine._pre_tool_use("WriteFile", "x")
assert(not allowed and reason:find("indisponível", 1, true),
  "remote execution fails closed when approval backend is missing")
backend.handler = function() return "always", "" end
allowed, reason = engine._pre_tool_use("WriteFile", "x")
assert(not allowed and reason:find("negada ou cancelada", 1, true),
  "remote approval cannot persist an always rule")
print("gateway_permission_policy_spec: OK")
