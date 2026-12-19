local limits = require("agent.gateway.http.limits")
local app_adapter = require("agent.gateway.app_adapter")
local request_parser, response, auth, events, pairing_limit = require("agent.gateway.http.request"), require("agent.gateway.http.response"), require("agent.gateway.http.auth"), require("agent.gateway.http.events"), require("agent.gateway.http.pairing_limit")

local function dispatch(conn, request, modules, ctx, state)
  if app_adapter.dispatch(conn, request, modules, ctx, state) then return end
  local json, facade, store = modules.json, modules.facade, modules.store
  if request.path == "/health" and request.method == "GET" then
    return response.send_response(conn, json, 200, { status = "ok", service = "termai-gateway" })
  end

  local required_scope
  if request.path == "/api/v1/pair" and request.method == "POST" then
    if not pairing_limit.allow(conn, state, request, modules.trusted_proxy_secret) then
      return response.send_error(conn, json, 429, "pairing_rate_limited")
    end
    local body, body_error = request_parser.parse_json_body(json, request)
    if not body then
      return response.send_error(conn, json, body_error == "unsupported_media_type" and 415 or 400, body_error)
    end
    local token, device = modules.pairing.exchange(body.code)
    if not token then
      return response.send_error(conn, json, 401, device and device.code or "invalid_pairing_code")
    end
    return response.send_response(conn, json, 200, {
      accessToken = token, tokenType = "Bearer", device = device,
    })
  end

  if request.path == "/api/v1/capabilities" or request.path == "/api/v1/sessions"
    or request.path == "/api/v1/sessions/current" then required_scope = "sessions:read"
  elseif request.path == "/api/v1/events" then required_scope = "events:read"
  elseif request.path:match("^/api/v1/sessions/[^/]+/snapshot$")
    or request.path:match("^/api/v1/sessions/[^/]+/approvals$") then
    required_scope = "sessions:read"
  elseif request.path:match("^/api/v1/sessions/[^/]+/runs$")
    or request.path:match("^/api/v1/sessions/[^/]+/runs/[^/]+/cancel$") then
    required_scope = "messages:write"
  elseif request.path:match("^/api/v1/sessions/[^/]+/runs/[^/]+$") then
    required_scope = "sessions:read"
  elseif request.path:match("^/api/v1/sessions/[^/]+/runs/[^/]+/cancel$")
    or request.path:match("^/api/v1/sessions/[^/]+/approvals/[^/]+/decision$") then
    required_scope = request.path:find("/approvals/", 1, true) and "approvals:decide" or "messages:write"
  else
    return response.send_error(conn, json, 404, "route_not_found")
  end

  local device, auth_error = auth.authenticate(request, store, required_scope)
  if not device then
    return response.send_error(conn, json, auth_error == "insufficient_scope" and 403 or 401, auth_error)
  end

  if request.path == "/api/v1/capabilities" and request.method == "GET" then
    local capabilities = facade.capabilities()
    capabilities.approvals.decisions = true
    return response.send_response(conn, json, 200, capabilities)
  end
  if request.path == "/api/v1/sessions" and request.method == "GET" then
    return response.send_response(conn, json, 200, { sessions = facade.list_sessions() })
  end
  if request.path == "/api/v1/sessions/current" and request.method == "GET" then
    return response.send_response(conn, json, 200, facade.snapshot(ctx.session_id))
  end

  local session_id = request.path:match("^/api/v1/sessions/([%w%-_]+)/snapshot$")
  if session_id and request.method == "GET" then
    local snapshot, err = facade.snapshot(session_id)
    if not snapshot then return response.send_error(conn, json, 404, err.code) end
    return response.send_response(conn, json, 200, snapshot)
  end

  session_id = request.path:match("^/api/v1/sessions/([%w%-_]+)/approvals$")
  if session_id and request.method == "GET" then
    if session_id ~= ctx.session_id then return response.send_error(conn, json, 404, "session_context_unavailable") end
    return response.send_response(conn, json, 200, { approvals = modules.approvals.pending_for(session_id) })
  end

  local approval_session, approval_id = request.path:match(
    "^/api/v1/sessions/([%w%-_]+)/approvals/([%w%-_]+)/decision$")
  if approval_session and request.method == "POST" then
    local body, body_error = request_parser.parse_json_body(json, request)
    if not body then
      return response.send_error(conn, json, body_error == "unsupported_media_type" and 415 or 400, body_error)
    end
    local ok, err = modules.approvals.decide(approval_session, approval_id, body.decision)
    if not ok then return response.send_error(conn, json, 409, err and err.code or "approval_decision_failed") end
    return response.send_response(conn, json, 200, { accepted = true, approvalId = approval_id })
  end

  local run_session, run_id = request.path:match(
    "^/api/v1/sessions/([%w%-_]+)/runs/([%w%-_]+)$")
  if run_session and request.method == "GET" then
    local run, err = facade.get_run(run_session, run_id)
    if not run then return response.send_error(conn, json, 404, err and err.code or "run_not_found") end
    return response.send_response(conn, json, 200, run)
  end

  run_session, run_id = request.path:match(
    "^/api/v1/sessions/([%w%-_]+)/runs/([%w%-_]+)/cancel$")
  if run_session and request.method == "POST" then
    local ok, err = facade.cancel_run(run_session, run_id)
    if not ok then return response.send_error(conn, json, 404, err and err.code or "run_not_found") end
    return response.send_response(conn, json, 200, { accepted = true, runId = run_id })
  end

  run_session = request.path:match("^/api/v1/sessions/([%w%-_]+)/runs$")
  if run_session and request.method == "POST" then
    if run_session ~= ctx.session_id then return response.send_error(conn, json, 404, "session_context_unavailable") end
    if state.turn_pending or modules.runtime.active_run() then
      return response.send_error(conn, json, 409, "session_busy")
    end
    local body, body_error = request_parser.parse_json_body(json, request)
    if not body then
      return response.send_error(conn, json, body_error == "unsupported_media_type" and 415 or 400, body_error)
    end
    if type(body.message) ~= "string" or body.message == "" or #body.message > limits.MAX_MESSAGE_BYTES then
      return response.send_error(conn, json, 400, "invalid_message")
    end
    state.turn_pending = true
    local run, run_error = facade.start_turn(ctx, body.message, {
      source = "gateway",
      on_complete = function(result, err)
        if not result then modules.log("gateway_turn_failed", tostring(err and err.code or "execution_error")) end
        state.turn_pending = false
      end,
    })
    if not run then
      state.turn_pending = false
      return response.send_error(conn, json, 409, run_error and run_error.code or "turn_rejected")
    end
    return response.send_response(conn, json, 202, {
      accepted = true, sessionId = run_session, runId = run.runId, status = run.status,
    })
  end

  if request.path == "/api/v1/events" and request.method == "GET" then
    local selected_session = request.query.sessionId
    if selected_session and selected_session ~= ctx.session_id then
      return response.send_error(conn, json, 404, "session_context_unavailable")
    end
    return events.stream_events(conn, request, modules, facade, selected_session)
  end

  return response.send_error(conn, json, 405, "method_not_allowed")
end

return dispatch
