package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local copas_ok, copas = pcall(require, "copas")
local socket_ok, socket = pcall(require, "socket")
if not copas_ok or not socket_ok then
  print("copas_gateway_http_spec: SKIP (Copas/LuaSocket unavailable)")
  return
end

local json = require("json")
local http_server = require("agent.gateway.http_server")
local listener = assert(socket.bind("127.0.0.1", 0))
local _, port = listener:getsockname()
local state = { running = true, connections = 0, turn_pending = false, stop_sse = false }
local calls = { turn = 0, unsubscribe = 0, pairing = 0 }
local ctx = { session_id = "session-a" }

local facade = {
  capabilities = function()
    return { protocolVersion = 1, approvals = { decisions = false } }
  end,
  list_sessions = function() return { { id = "session-a" } } end,
  snapshot = function(id)
    return { currentSession = { id = id or "session-a" }, eventCursor = "generation:0" }
  end,
  events_since = function(cursor)
    assert(cursor == "generation:0", "reconnect cursor is passed unchanged to the runtime")
    return {
      events = {{
        cursor = "generation:1", eventId = "generation:1", sequence = 1,
        sessionId = "session-a", runId = "run-1", type = "message.delta",
        payload = { delta = "replayed" },
      }},
      cursor = "generation:1",
    }
  end,
  subscribe = function() return 7 end,
  unsubscribe = function() calls.unsubscribe = calls.unsubscribe + 1; return true end,
  start_turn = function(_, message, opts)
    calls.turn = calls.turn + 1
    assert(message == "hello from android")
    assert(opts.source == "gateway")
    return { runId = "run-1", sessionId = "session-a", status = "queued" }
  end,
  get_run = function(session_id, run_id)
    assert(session_id == "session-a" and run_id == "run-1")
    return { runId = run_id, sessionId = session_id, status = "running" }
  end,
  cancel_run = function() return true end,
  get_run = function() return { status = "completed" } end,
}
local store = {
  authenticate = function(token, scope)
    if token ~= string.rep("a", 64) then return nil, { code = "invalid_token" } end
    if scope == "messages:write" and token == string.rep("b", 64) then
      return nil, { code = "insufficient_scope" }
    end
    return { id = "device-1", scopes = { scope } }
  end,
}
local modules = {
  copas = copas, socket = socket, json = json, facade = facade, store = store,
  approvals = {
    pending_for = function() return {} end,
    decide = function() return true end,
  },
  pairing = {
    exchange = function(code)
      calls.pairing = calls.pairing + 1
      if code == "123456" then return string.rep("a", 64), { id = "device-paired" } end
      return nil, { code = "invalid_or_expired_pairing_code" }
    end,
  },
  runtime = { active_run = function() return nil end },
  running = function() return state.running and not state.stop_sse end,
  log = function() end,
}

copas.addserver(listener, copas.handler(function(raw)
  http_server.handle_client(raw, modules, ctx, state)
end))

local function request(raw_request)
  local client = copas.wrap(assert(socket.tcp()))
  client:settimeout(5)
  assert(client:connect("127.0.0.1", port))
  assert(client:send(raw_request))
  local response, err, partial = client:receive("*a")
  client:close()
  assert(response or partial, tostring(err))
  return response or partial
end

local finished = false
copas.addthread(function()
  local pair_body = json.encode({ code = "123456" })
  local paired = request("POST /api/v1/pair HTTP/1.1\r\nHost: localhost\r\n"
    .. "Content-Type: application/json\r\nContent-Length: " .. #pair_body .. "\r\n"
    .. "Connection: close\r\n\r\n" .. pair_body)
  assert(paired:match("^HTTP/1%.1 200"), "valid pairing code exchanges for a bearer token")
  assert(paired:find('"accessToken"', 1, true), "pairing returns the access token once")

  local no_auth = request("GET /api/v1/sessions HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
  assert(no_auth:match("^HTTP/1%.1 401"), "protected route rejects missing bearer token")

  local capabilities = request("GET /api/v1/capabilities HTTP/1.1\r\nHost: localhost\r\n"
    .. "Authorization: Bearer " .. string.rep("a", 64) .. "\r\nConnection: close\r\n\r\n")
  assert(capabilities:match("^HTTP/1%.1 200"), "Gateway capabilities are authenticated")
  assert(capabilities:find('"decisions":true', 1, true), "Gateway advertises its approval decision route")

  local sessions = request("GET /api/v1/sessions HTTP/1.1\r\nHost: localhost\r\n"
    .. "Authorization: Bearer " .. string.rep("a", 64) .. "\r\nConnection: close\r\n\r\n")
  assert(sessions:match("^HTTP/1%.1 200"), "valid device can read sessions")
  assert(sessions:find('"session%-a"') or sessions:find("session%-a"), "session payload is returned")

  local turn_body = json.encode({ message = "hello from android" })
  local turn = request("POST /api/v1/sessions/session-a/runs HTTP/1.1\r\nHost: localhost\r\n"
    .. "Authorization: Bearer " .. string.rep("a", 64) .. "\r\n"
    .. "Content-Type: application/json\r\nContent-Length: " .. #turn_body .. "\r\n"
    .. "Connection: close\r\n\r\n" .. turn_body)
  assert(turn:match("^HTTP/1%.1 202"), "remote prompt is accepted asynchronously")
  assert(turn:find('"accepted":true'), "accepted receipt is returned")

  state.stop_sse = true
  local events = request("GET /api/v1/events?sessionId=session-a HTTP/1.1\r\nHost: localhost\r\n"
    .. "Authorization: Bearer " .. string.rep("a", 64) .. "\r\nConnection: close\r\n\r\n")
  assert(events:match("^HTTP/1%.1 200"), "SSE endpoint opens")
  assert(events:find("text/event-stream", 1, true), "SSE content type is set")
  assert(events:find("event: snapshot", 1, true), "new clients receive an initial snapshot")

  local resumed = request("GET /api/v1/events?sessionId=session-a HTTP/1.1\r\nHost: localhost\r\n"
    .. "Authorization: Bearer " .. string.rep("a", 64) .. "\r\n"
    .. "Last-Event-ID: generation:0\r\nConnection: close\r\n\r\n")
  assert(resumed:match("^HTTP/1%.1 200"), "SSE reconnect accepts the last event cursor")
  assert(resumed:find("id: generation:1\n", 1, true), "replayed event keeps the runtime cursor")
  assert(resumed:find("event: message.delta", 1, true), "reconnect replays events after the cursor")
  assert(not resumed:find("id: :1\n", 1, true), "replay never emits a malformed empty-generation cursor")

  assert(calls.turn == 1, "run endpoint dispatches exactly one runtime turn")
  assert(calls.unsubscribe == 2, "SSE subscriptions are released after each disconnect")

  local invalid_pair_body = json.encode({ code = "000000" })
  for _ = 1, 4 do
    local invalid_pair = request("POST /api/v1/pair HTTP/1.1\r\nHost: localhost\r\n"
      .. "Content-Type: application/json\r\nContent-Length: " .. #invalid_pair_body .. "\r\n"
      .. "Connection: close\r\n\r\n" .. invalid_pair_body)
    assert(invalid_pair:match("^HTTP/1%.1 401"), "invalid pairing codes are rejected")
  end
  local limited = request("POST /api/v1/pair HTTP/1.1\r\nHost: localhost\r\n"
    .. "Content-Type: application/json\r\nContent-Length: " .. #invalid_pair_body .. "\r\n"
    .. "Connection: close\r\n\r\n" .. invalid_pair_body)
  assert(limited:match("^HTTP/1%.1 429"), "pairing attempts are rate limited per peer")

  state.running = false
  copas.removeserver(listener)
  listener:close()
  finished = true
end)

copas.loop()
assert(finished, "Copas loop shuts down after the test client finishes")
print("copas_gateway_http_spec: OK")
