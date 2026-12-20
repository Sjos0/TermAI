package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local copas_ok, copas = pcall(require, "copas")
local socket_ok, socket = pcall(require, "socket")
if not copas_ok or not socket_ok then
  print("copas_gateway_http_spec: SKIP (Copas/LuaSocket unavailable)")
  return
end

local json = require("json")
local http_server = require("agent.gateway.http_server")
local function read_rss_kib()
  collectgarbage("collect")
  local file = io.open("/proc/self/status", "r")
  if not file then return nil end
  local status = file:read("*a")
  file:close()
  return tonumber(status:match("VmRSS:%s+(%d+)%s+kB"))
end
local listener = assert(socket.bind("127.0.0.1", 0))
local _, port = listener:getsockname()
local state = { running = true, connections = 0, turn_pending = false, stop_sse = false }
local calls = { turn = 0, unsubscribe = 0, pairing = 0, approval = 0 }
local ctx = { session_id = "session-a" }
local active_run, stream_listener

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
  subscribe = function(_, callback) stream_listener = callback; return 7 end,
  unsubscribe = function() calls.unsubscribe = calls.unsubscribe + 1; stream_listener = nil; return true end,
  start_turn = function(_, message, opts)
    calls.turn = calls.turn + 1
    assert(message == "hello from android")
    assert(opts.source == "gateway")
    local run = { runId = "run-" .. tostring(calls.turn), sessionId = "session-a", status = "queued" }
    if stream_listener then
      for _, event in ipairs({
        { type = "message.delta", payload = { delta = "hello" } },
        { type = "tool.started", payload = { name = "bash" } },
        { type = "approval.requested", payload = { approvalId = "approval-1" } },
        { type = "run.completed", payload = {} },
      }) do
        event.runId, event.cursor, event.createdAt = run.runId, "generation:1", "2026-12-19T11:00:00Z"
        stream_listener(event)
      end
    end
    return run
  end,
  get_run = function(session_id, run_id)
    return { runId = run_id, sessionId = session_id, status = "completed" }
  end,
  cancel_run = function() return true end,
}
local store = {
  authenticate = function(token, scope)
    if token == string.rep("b", 64) then return nil, { code = "insufficient_scope" } end
    if token ~= string.rep("a", 64) then return nil, { code = "invalid_token" } end
    return { id = "device-1", scopes = { scope } }
  end,
}
local modules = {
  copas = copas, socket = socket, json = json, facade = facade, store = store,
  approvals = {
    pending_for = function() return {} end,
    get = function(id) return id == "approval-1" and { sessionId = "session-a" } or nil end,
    decide = function(session_id, id, decision)
      calls.approval = calls.approval + 1
      assert(session_id == "session-a" and id == "approval-1")
      assert(decision == "once" or decision == "deny")
      return true
    end,
  },
  pairing = {
    exchange = function(code)
      calls.pairing = calls.pairing + 1
      if code == "123456" and not state.pairing_code_used then
        state.pairing_code_used = true
        return string.rep("a", 64), { id = "device-paired" }
      end
      return nil, { code = "invalid_or_expired_pairing_code" }
    end,
  },
  runtime = { active_run = function() return active_run end },
  app = {
    version = "1.42.3",
    sessions = function() return {{ id = "session-a", title = "Test", updated_at = "now", preview = "hi" }} end,
    messages = function(id)
      if id == "session-a" then return {{ role = "user", content = "hi", created_at = "now" }} end
    end,
    create_session = function() return "session-b" end,
    select_session = function(_, id)
      if id == "session-a" then return true end
      return nil, { code = "session_not_found" }
    end,
    model_catalog = function()
      return { providers = {{ name = "demo", models = {{ id = "m1", primary = true }} }} }
    end,
    set_primary = function(_, provider, model)
      if provider == "demo" and model == "m1" then
        return { provider = provider, model = model, primary = true }
      end
      return nil, { code = "model_not_found" }
    end,
  },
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

local function app_request(method, path, body, bearer)
  local encoded, nl = body and json.encode(body) or "", string.char(13, 10)
  local raw = method .. " " .. path .. " HTTP/1.1" .. nl .. "Host: localhost" .. nl
  if bearer ~= false then raw = raw .. "Authorization: Bearer " .. string.rep("a", 64) .. nl end
  if body then raw = raw .. "Content-Type: application/json" .. nl end
  raw = raw .. "Content-Length: " .. #encoded .. nl .. "Connection: close" .. nl .. nl .. encoded
  return request(raw)
end

local function app_stream_request()
  local client, nl = copas.wrap(assert(socket.tcp())), string.char(13, 10)
  client:settimeout(5)
  local started = socket.gettime()
  local body = json.encode({ content = "hello from android" })
  assert(client:connect("127.0.0.1", port))
  assert(client:send("POST /sessions/session-a/messages HTTP/1.1" .. nl
    .. "Host: localhost" .. nl .. "Authorization: Bearer " .. string.rep("a", 64) .. nl
    .. "Content-Type: application/json" .. nl .. "Content-Length: " .. #body .. nl
    .. "Connection: close" .. nl .. nl .. body))
  local lines, status, first_token_ms = {}, assert(client:receive("*l")), nil
  assert(status:match("^HTTP/1%.1 200"))
  lines[#lines + 1] = status
  while true do
    local line = assert(client:receive("*l"))
    if line == "" or line == string.char(13) then break end
    lines[#lines + 1] = line
  end
  while true do
    local line = client:receive("*l")
    if not line then break end
    lines[#lines + 1] = line
    if not first_token_ms and line == "event: token" then
      first_token_ms = (socket.gettime() - started) * 1000
    end
  end
  client:close()
  return table.concat(lines, string.char(10)), first_token_ms
end

local finished = false
copas.addthread(function()
  local pair_body = json.encode({ code = "123456" })
  local paired = request("POST /api/v1/pair HTTP/1.1\r\nHost: localhost\r\n"
    .. "Content-Type: application/json\r\nContent-Length: " .. #pair_body .. "\r\n"
    .. "Connection: close\r\n\r\n" .. pair_body)
  assert(paired:match("^HTTP/1%.1 200"), "valid pairing code exchanges for a bearer token")
  assert(paired:find('"accessToken"', 1, true), "pairing returns the access token once")
  local health = request("GET /health HTTP/1.1\r\nHost: localhost\r\n"
    .. "Authorization: Bearer " .. string.rep("a", 64) .. "\r\nConnection: close\r\n\r\n")
  assert(health:match("^HTTP/1%.1 200") and health:find('"ok":true', 1, true),
    "health is served by the authenticated app adapter")
  local health_no_auth = request("GET /health HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
  assert(health_no_auth:match("^HTTP/1%.1 401"), "health rejects missing bearer tokens")
  local health_insufficient = request("GET /health HTTP/1.1\r\nHost: localhost\r\n"
    .. "Authorization: Bearer " .. string.rep("b", 64) .. "\r\nConnection: close\r\n\r\n")
  assert(health_insufficient:match("^HTTP/1%.1 403"), "health rejects insufficient scopes")
  local health_invalid = request("GET /health HTTP/1.1\r\nHost: localhost\r\n"
    .. "Authorization: Bearer " .. string.rep("e", 64) .. "\r\nConnection: close\r\n\r\n")
  assert(health_invalid:match("^HTTP/1%.1 401"), "health rejects invalid bearer tokens")
  local health_wrong_method = request("POST /health HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
  assert(health_wrong_method:match("^HTTP/1%.1 405"), "health rejects unsupported methods")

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

  local app_health = app_request("GET", "/health")
  assert(app_health:match("^HTTP/1%.1 200") and app_health:find('"termai":"1.42.3"', 1, true))
  assert(app_request("GET", "/health", nil, false):match("^HTTP/1%.1 401"))
  assert(app_request("GET", "/sessions"):find('"session-a"', 1, true))
  assert(app_request("POST", "/sessions"):find('"id":"session-b"', 1, true))
  assert(app_request("GET", "/sessions/session-a/messages"):find('"role":"user"', 1, true))
  local first_event_samples, app_turn = {}, nil
  for index = 1, 100 do
    local streamed, first_token_ms = app_stream_request()
    assert(streamed:find("event: token", 1, true) and streamed:find("event: tool", 1, true))
    assert(streamed:find("event: approval_request", 1, true) and streamed:find("event: done", 1, true))
    assert(streamed:find("id: generation:1", 1, true), "runtime cursor is preserved as SSE id")
    assert(streamed:find('"timestamp":"2026-12-19T11:00:00Z"', 1, true))
    assert(first_token_ms, "first token event is flushed")
    first_event_samples[index] = first_token_ms
    if index == 1 then app_turn = streamed end
  end
  assert(app_turn:find("id: generation:1", 1, true), "runtime cursor is preserved as SSE id")
  assert(app_turn:find('"timestamp":"2026-12-19T11:00:00Z"', 1, true))
  assert(app_turn:find('"session_id":"session-a"', 1, true))
  table.sort(first_event_samples)
  print(string.format("gateway_app_sse_first_event_p50_ms=%.3f", first_event_samples[50]))
  print(string.format("gateway_app_sse_first_event_p95_ms=%.3f", first_event_samples[95]))
  print("gateway_app_sse_first_event_samples=100")
  active_run = { sessionId = "session-a", runId = "run-stop" }
  assert(app_request("POST", "/sessions/session-a/stop"):find('"accepted":true', 1, true))
  active_run = nil
  assert(app_request("POST", "/approvals/approval-1", { approved = true }):find('"accepted":true', 1, true))
  assert(calls.approval == 1)
  assert(app_request("GET", "/models"):find('"primary":true', 1, true))
  assert(app_request("POST", "/models/primary", { provider = "demo", model = "m1" }):find('"primary":true', 1, true))

  local health_samples = {}
  for _ = 1, 100 do
    local started = socket.gettime()
    local measured = app_request("GET", "/health")
    assert(measured:match("^HTTP/1%.1 200"))
    health_samples[#health_samples + 1] = (socket.gettime() - started) * 1000
  end
  table.sort(health_samples)
  print(string.format("gateway_app_health_loopback_p50_ms=%.3f", health_samples[50]))
  print(string.format("gateway_app_health_loopback_p95_ms=%.3f", health_samples[95]))
  print("gateway_app_health_loopback_requests=100")

  local idle_rss = read_rss_kib()
  local function open_idle_sse()
    local client, nl = copas.wrap(assert(socket.tcp())), string.char(13, 10)
    client:settimeout(5)
    assert(client:connect("127.0.0.1", port))
    assert(client:send("GET /api/v1/events?sessionId=session-a HTTP/1.1" .. nl
      .. "Host: localhost" .. nl .. "Authorization: Bearer " .. string.rep("a", 64)
      .. nl .. "Connection: close" .. nl .. nl))
    while true do
      local line = assert(client:receive("*l"))
      if line == "" or line == string.char(13) then break end
    end
    return client
  end
  local idle_clients = {}
  for index = 1, 4 do idle_clients[index] = open_idle_sse() end
  copas.sleep(0.1)
  local four_sse_rss = read_rss_kib()
  print("gateway_http_idle_rss_kib=" .. tostring(idle_rss))
  print("gateway_http_four_sse_rss_kib=" .. tostring(four_sse_rss))
  print("gateway_http_four_sse_delta_kib="
    .. tostring(idle_rss and four_sse_rss and four_sse_rss - idle_rss))
  state.stop_sse = true
  copas.sleep(1.1)
  for _, client in ipairs(idle_clients) do client:close() end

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

  assert(calls.turn == 101, "versioned and app routes each dispatch one runtime turn")
  assert(calls.unsubscribe == 106, "SSE subscriptions are released after each disconnect")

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
