package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local json = require("json")
local adapter = require("agent.gateway.app_adapter")
local token = string.rep("a", 64)
local messages_only_token = string.rep("c", 64)
local models_only_token = string.rep("d", 64)
local tui_session_id = "TUI:main:a3f9c2"
local selected_session = "session-a"
local calls, listeners = { selected = 0, created = 0, cancelled = 0, decision = nil }, {}
local active = nil
local ctx = { session_id = "session-a" }
local app = {
  version = "1.42.3",
  sessions = function() return {{ id = "session-a", title = "Hello", preview = "Hi" }} end,
  messages = function(id)
    if id ~= "session-a" and id ~= tui_session_id then return nil end
    return {{ role = "user", content = "Hi", created_at = "2026-12-19T10:00:00Z" }}
  end,
  create_session = function()
    calls.created = calls.created + 1
    return "session-b"
  end,
  select_session = function(_, id)
    calls.selected = calls.selected + 1
    if id ~= "session-a" and id ~= tui_session_id then return nil, { code = "session_not_found" } end
    selected_session = id
    return true
  end,
  model_catalog = function()
    return { providers = {{ name = "test", models = {{ id = "m1", primary = true }} }} }
  end,
  set_primary = function(_, provider, model)
    if provider ~= "test" or model ~= "m1" then return nil, { code = "model_not_found" } end
    return { provider = provider, model = model, primary = true }
  end,
}
local facade = {
  subscribe = function(id, callback) listeners[id] = callback; return "listener-1" end,
  unsubscribe = function() calls.unsubscribed = true; return true end,
  start_turn = function(_, content, opts)
    assert(content == "hello from android" and opts.source == "gateway")
    local emit = listeners[selected_session]
    for _, event in ipairs({
      { type = "message.delta", payload = { delta = "hello" } },
      { type = "tool.started", payload = { name = "bash" } },
      { type = "approval.requested", payload = { approvalId = "approval-1" } },
      { type = "run.completed", payload = {} },
    }) do
      event.runId, event.cursor = "run-1", "generation:1"
      emit(event)
    end
    return { runId = "run-1" }
  end,
  get_run = function() return { status = "completed" } end,
  cancel_run = function(id, run_id)
    calls.cancelled = calls.cancelled + 1
    assert((id == "session-a" or id == tui_session_id) and run_id == "run-2")
    return true
  end,
}
local modules = {
  json = json, app = app, facade = facade, runtime = { active_run = function() return active end },
  store = { authenticate = function(value, scope)
    if value == string.rep("b", 64) then return nil, { code = "insufficient_scope" } end
    if value == messages_only_token then
      if scope == "models:write" then return nil, { code = "insufficient_scope" } end
      return { id = "device-messages", scopes = { "messages:write" } }
    end
    if value == models_only_token then
      if scope ~= "models:write" then return nil, { code = "insufficient_scope" } end
      return { id = "device-models", scopes = { "models:write" } }
    end
    if value ~= token then return nil, { code = "invalid_token" } end
    return { id = "device-1" }
  end },
  approvals = {
    get = function(id)
      if id == "approval-1" then return { sessionId = "session-a" } end
    end,
    decide = function(session_id, id, decision)
      calls.decision = { session_id, id, decision }
      return true
    end,
  },
  copas = { sleep = function() end },
  running = function() return true end,
}
local function invoke(method, path, value, bearer)
  local conn = { output = "" }
  function conn:send(data) self.output = self.output .. data; return #data end
  local body = value and json.encode(value) or ""
  local headers = { ["content-type"] = "application/json" }
  if bearer ~= false then headers.authorization = "Bearer " .. (bearer or token) end
  local req = { method = method, path = path, body = body, headers = headers }
  adapter.dispatch(conn, req, modules, ctx, {})
  return conn.output
end

assert(invoke("GET", "/health"):match("HTTP/1%.1 200"))
assert(invoke("GET", "/health"):find('"termai":"1.42.3"', 1, true))
local no_auth = invoke("GET", "/health", nil, false)
assert(no_auth:match("HTTP/1%.1 401"))
assert(invoke("GET", "/health", nil, string.rep("b", 64)):match("HTTP/1%.1 403"))
assert(invoke("GET", "/health", nil, string.rep("e", 64)):match("HTTP/1%.1 401"))
assert(invoke("POST", "/health", nil, false):match("HTTP/1%.1 405"), "health rejects unsupported methods before authentication")
assert(invoke("POST", "/health"):match("HTTP/1%.1 405"), "health method contract is stable for authenticated clients")
assert(invoke("GET", "/sessions"):find('"session-a"', 1, true))
assert(invoke("POST", "/sessions"):find('"id":"session%-b"') or calls.created == 1)
assert(invoke("GET", "/sessions/session-a/messages"):find('"role":"user"', 1, true))
assert(invoke("GET", "/sessions/TUI:main:a3f9c2/messages"):find('"role":"user"', 1, true))
assert(invoke("GET", "/sessions/missing/messages"):match("HTTP/1%.1 404"))
assert(invoke("POST", "/sessions/session-a/messages", { content = "hello from android" }):find("event: token", 1, true))
assert(invoke("POST", "/sessions/TUI:main:a3f9c2/messages", { content = "hello from android" }):find("event: token", 1, true))
assert(invoke("POST", "/sessions/session-a/messages", { content = "  " }):match("HTTP/1%.1 400"))
active = { sessionId = "session-a", runId = "busy" }
assert(invoke("POST", "/sessions/session-a/messages", { content = "busy" }):match("HTTP/1%.1 409"))
active = nil
local streamed = invoke("POST", "/sessions/session-a/messages", { content = "hello from android" })
assert(streamed:find("event: tool", 1, true))
assert(streamed:find("event: approval_request", 1, true))
assert(streamed:find("event: done", 1, true))
assert(calls.unsubscribed)
active = { sessionId = tui_session_id, runId = "run-2" }
assert(invoke("POST", "/sessions/TUI:main:a3f9c2/stop"):find('"accepted":true', 1, true))
assert(calls.cancelled == 1)
active = nil
assert(invoke("POST", "/approvals/approval-1", { approved = false }):find('"accepted":true', 1, true))
assert(calls.decision[1] == "session-a" and calls.decision[3] == "deny")
assert(invoke("POST", "/approvals/missing", { approved = true }):match("HTTP/1%.1 404"))
assert(invoke("GET", "/models"):find('"primary":true', 1, true))
assert(invoke("POST", "/models/primary", { provider = "test", model = "m1" }, messages_only_token):match("HTTP/1%.1 403"))
assert(invoke("POST", "/models/primary", { provider = "test", model = "m1" }, models_only_token):find('"primary":true', 1, true))
assert(invoke("POST", "/models/primary", { provider = "missing", model = "m1" }):match("HTTP/1%.1 404"))
assert(invoke("DELETE", "/sessions"):match("HTTP/1%.1 405"))
print("gateway_app_adapter_spec: OK")
