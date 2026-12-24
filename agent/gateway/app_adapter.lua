-- Traduz as nove rotas do app para as fachadas já existentes do Gateway/runtime.
local request = require("agent.gateway.http.request")
local response = require("agent.gateway.http.response")
local auth = require("agent.gateway.http.auth")
local limits = require("agent.gateway.http.limits")
local events = require("agent.gateway.http.events")
local M = {}

local function valid_session_id(id)
  -- Preserve legacy opaque IDs and accept the exact TUI format emitted by session.generate.id().
  return type(id) == "string" and (id:match("^[%w_%-]+$") ~= nil
    or id:match("^TUI:main:%x%x%x%x%x%x$") ~= nil)
end

local function match(path, method)
  if path == "/health" then return "health", nil, "sessions:read" end
  if path == "/sessions" then return method == "POST" and "create" or "sessions", nil,
    method == "POST" and "messages:write" or "sessions:read" end
  if path == "/models" then return "models", nil, "sessions:read" end
  local id = path:match("^/sessions/([^/]+)/activities$")
  if valid_session_id(id) then return "activities", id, "sessions:read" end
  id = path:match("^/sessions/([^/]+)/messages$")
  if valid_session_id(id) then
    return "messages", id, method == "POST" and "messages:write" or "sessions:read"
  end
  id = path:match("^/sessions/([^/]+)/stop$")
  if valid_session_id(id) then return "stop", id, "messages:write" end
  id = path:match("^/approvals/([%w_%-]+)$"); if id then return "approval", id, "approvals:decide" end
  if path == "/models/primary" then return "primary", nil, "models:write" end
end

local function body(conn, json, req)
  local value, err = request.parse_json_body(json, req)
  if value then return value end
  response.send_error(conn, json, err == "unsupported_media_type" and 415 or 400, err)
  return nil
end

function M.dispatch(conn, req, modules, ctx, state)
  local kind, id, scope = match(req.path, req.method)
  if not kind then return require("agent.gateway.agent_routes").dispatch(conn, req, modules, ctx) end
  if kind == "health" and req.method ~= "GET" then
    response.send_error(conn, modules.json, 405, "method_not_allowed")
    return true
  end
  local device, auth_error = auth.authenticate(req, modules.store, scope)
  if not device then response.send_error(conn, modules.json,
    auth_error == "insufficient_scope" and 403 or 401, auth_error); return true end
  local json, app = modules.json, modules.app
  if (kind == "sessions" and req.method ~= "GET")
      or (kind == "create" and req.method ~= "POST")
      or (kind == "activities" and req.method ~= "GET")
      or (kind == "messages" and req.method ~= "GET" and req.method ~= "POST")
      or (kind == "stop" and req.method ~= "POST")
      or (kind == "approval" and req.method ~= "POST")
      or (kind == "models" and req.method ~= "GET")
      or (kind == "primary" and req.method ~= "POST") then
    response.send_error(conn, json, 405, "method_not_allowed")
    return true
  end

  if kind == "health" then
    response.send_response(conn, json, 200, { ok = true, termai = app.version })
  elseif kind == "sessions" then
    response.send_response(conn, json, 200, app.sessions())
  elseif kind == "create" then
    if modules.runtime.active_run() then
      response.send_error(conn, json, 409, "runtime_busy")
    else
      local created, err = app.create_session(ctx)
      if not created then response.send_error(conn, json, 500, err.code)
      else response.send_response(conn, json, 200, { id = created }) end
    end
  elseif kind == "activities" then
    local activities = app.activities(id)
    if not activities then response.send_error(conn, json, 404, "session_not_found")
    else response.send_response(conn, json, 200, activities) end
  elseif kind == "messages" and req.method == "GET" then
    local history = app.messages(id)
    if not history then response.send_error(conn, json, 404, "session_not_found")
    else response.send_response(conn, json, 200, history) end
  elseif kind == "messages" then
    local value = body(conn, json, req)
    if not value then return true end
    if type(value.content) ~= "string" or value.content:match("^%s*$")
        or #value.content > limits.MAX_MESSAGE_BYTES then
      response.send_error(conn, json, 400, "invalid_message")
    elseif modules.runtime.active_run() then
      response.send_error(conn, json, 409, "runtime_busy")
    else
      local selected, select_error = app.select_session(ctx, id)
      if not selected then
        response.send_error(conn, json,
          select_error.code == "session_not_found" and 404 or 500, select_error.code)
      else
        local streamed, stream_error = events.stream_events(conn, req, modules, modules.facade, id, {
          start_turn = function()
            return modules.facade.start_turn(ctx, value.content, { source = "gateway" })
          end,
        })
        if streamed == nil then
          response.send_error(conn, json,
            stream_error.code == "runtime_busy" and 409 or 500, stream_error.code)
        end
      end
    end
  elseif kind == "stop" then
    local active = modules.runtime.active_run()
    if not active or active.sessionId ~= id then
      response.send_error(conn, json, 404, "run_not_found")
    else
      local stopped, err = modules.facade.cancel_run(id, active.runId)
      if not stopped then response.send_error(conn, json, 409, err.code)
      else response.send_response(conn, json, 200, { accepted = true, run_id = active.runId }) end
    end
  elseif kind == "approval" then
    local value = body(conn, json, req)
    if not value then return true end
    if type(value.approved) ~= "boolean" then
      response.send_error(conn, json, 400, "invalid_approval_decision")
    else
      local pending = modules.approvals.get(id)
      if not pending then response.send_error(conn, json, 404, "approval_not_found")
      else
        local decision = value.approved and "once" or "deny"
        local accepted, err = modules.approvals.decide(pending.sessionId, id, decision)
        if not accepted then response.send_error(conn, json, 409, err.code)
        else response.send_response(conn, json, 200, {
          accepted = true, approval_id = id, idempotent = err and err.idempotent or false,
        }) end
      end
    end
  elseif kind == "models" then
    response.send_response(conn, json, 200, app.model_catalog())
  elseif kind == "primary" then
    local value = body(conn, json, req)
    if not value then return true end
    local changed, err = app.set_primary(ctx, value.provider, value.model)
    if not changed then
      local status = err.code == "model_not_found" and 404
        or err.code == "invalid_model_reference" and 400 or 500
      response.send_error(conn, json, status, err.code)
    else response.send_response(conn, json, 200, changed) end
  end
  return true
end

return M
