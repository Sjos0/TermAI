package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local current, active_ref = "session-a", "demo/m1"
local history = {
  { role = "user", content = "first message", timestamp = "2026-12-19T10:00:00Z" },
  { role = "assistant", content = "reply", timestamp = "2026-12-19T10:00:01Z" },
}
local session = {
  list = function()
    return {
      { id = "session-a", last_activity = "2026-12-19T10:00:01Z", model = active_ref },
      { id = "session-b", last_activity = "2026-12-19T09:00:00Z", model = active_ref },
    }
  end,
  new = function() current = "session-c"; return current end,
  switch = function(id) current = id; return history end,
  load_session_tokens = function() return 12, true end,
  status = function() return { model = active_ref } end,
  set_model = function(ref) active_ref = ref end,
}
local models = {
  list_providers = function() return {{ id = "demo", base_url = "https://private.invalid", key_count = 1 }} end,
  list = function() return {{ ref = "demo/m1", provider = "demo", id = "m1" }} end,
  get_active = function() return active_ref end,
  resolve = function(ref) return { ref = ref, apiKey = "never-return-this" } end,
  set_active = function(ref) active_ref = ref; return true end,
}
local config = {
  set = function(path, value) assert(path == "agents.defaults.model.primary"); config_value = value; return true end,
  load = function() return { agents = { defaults = { model = { primary = config_value } } } } end,
}
package.loaded["session"] = session
package.loaded["session.store"] = { read_messages = function(id)
  if id == "session-a" then return history end
  return {}
end }
package.loaded["models"] = models
package.loaded["config"] = config
package.loaded["prompt"] = { build = function(_, _, id) return "system:" .. id end }
package.loaded["tools"] = {}
local app = require("agent.runtime.app_facade")
local sessions = app.sessions()
assert(#sessions == 2 and sessions[1].title == "first message" and sessions[1].preview == "reply")
assert(app.messages("session-a")[1].created_at == "2026-12-19T10:00:00Z")
assert(app.messages("missing") == nil)
local ctx = { workspace = "/tmp", cfg = {}, msgs = {{ role = "system", content = "old" }} }
assert(app.create_session(ctx) == "session-c")
assert(ctx.session_id == "session-c" and #ctx.msgs == 1 and ctx.msgs[1].content == "system:session-c")
assert(app.select_session(ctx, "session-a"))
assert(ctx.session_id == "session-a" and #ctx.msgs == 3 and ctx.tokens == 12)
local catalog = app.model_catalog()
assert(catalog.providers[1].name == "demo" and catalog.providers[1].models[1].primary)
assert(not require("json").encode(catalog):find("never%-return%-this"))
local changed = app.set_primary(ctx, "demo", "m1")
assert(changed.primary and ctx.active.ref == "demo/m1" and active_ref == "demo/m1")
print("gateway_app_facade_spec: OK")
