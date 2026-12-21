local M = {}
local client_handler = require("agent.gateway.http.client")

function M.is_loopback(host)
  return host == "127.0.0.1" or host == "::1"
end

function M.tls_options(opts)
  opts = opts or {}
  if M.is_loopback(opts.host or "127.0.0.1") then return nil end
  if not opts.cert or not opts.key then
    return nil, { code = "tls_required_for_non_loopback_bind" }
  end
  return {
    mode = "server", protocol = "any", key = opts.key, certificate = opts.cert,
    verify = "none", options = { "all", "no_sslv2", "no_sslv3", "no_tlsv1", "no_tlsv1_1" },
  }
end

function M.validate_options(opts)
  opts = opts or {}
  local host, port = opts.host or "127.0.0.1", tonumber(opts.port) or 8765
  if type(host) ~= "string" or host == "" then return nil, { code = "invalid_gateway_host" } end
  if not port or port % 1 ~= 0 or port < 1 or port > 65535 then
    return nil, { code = "invalid_gateway_port" }
  end
  if (opts.cert and not opts.key) or (opts.key and not opts.cert) then
    return nil, { code = "tls_certificate_and_key_required_together" }
  end
  if not M.is_loopback(host) and (not opts.cert or not opts.key) then
    return nil, { code = "tls_required_for_non_loopback_bind" }
  end
  return true, { host = host, port = port }
end

function M.start(opts)
  opts = opts or {}
  local valid, normalized = M.validate_options(opts)
  if not valid then return nil, normalized end
  local host, port = normalized.host, normalized.port
  local loaded = opts.modules
  if not loaded then
    local dependencies = require("agent.gateway.dependencies")
    local ok, value = dependencies.load()
    if not ok then return nil, value end
    loaded = value
  end
  local socket, copas = loaded.socket, loaded.copas
  local tls, tls_error = M.tls_options(opts)
  if tls_error then return nil, tls_error end

  local ctx = opts.ctx or require("agent.context").build({ agent_id = opts.agent_id })
  local listener, bind_error = socket.bind(host, port)
  if not listener then return nil, { code = "gateway_bind_failed", detail = bind_error } end

  local store = require("agent.gateway.store")
  local approvals = require("agent.gateway.approvals")
  local pairing = require("agent.gateway.pairing")
  local facade = require("agent.runtime.facade")
  local runtime = require("agent.runtime")
  local state = { running = true, connections = 0, turn_pending = false }
  local modules = {
    copas = copas, socket = socket, json = require("json"),
    store = store, approvals = approvals, pairing = pairing, facade = facade, runtime = runtime,
    trusted_proxy_secret = opts.trusted_proxy_secret or os.getenv("TERMAI_TRUSTED_PROXY_SECRET"),
    app = require("agent.runtime.app_facade"),
    running = function() return state.running end,
    log = opts.log or function(event, detail)
      io.stderr:write("[GATEWAY] " .. tostring(event) .. ": " .. tostring(detail):sub(1, 240) .. "\n")
    end,
  }
  if opts.pair then
    local code, expires = pairing.create(opts.device_name or "Android device", opts.scopes)
    if not code then
      copas.removeserver(listener); listener:close()
      return nil, expires
    end
    io.write(string.format("[GATEWAY] Pairing code: %s (expires in %d seconds)\n", code, math.max(0, expires - os.time())))
    io.flush()
  end
  local handler_ok, handler = pcall(copas.handler,
    function(client) client_handler.handle_client(client, modules, ctx, state) end, tls)
  if not handler_ok then
    pcall(listener.close, listener)
    return nil, { code = "gateway_handler_setup_failed", detail = tostring(handler) }
  end
  local registered, register_error = pcall(copas.addserver, listener, handler, opts.timeout or 60, "termai-gateway")
  if not registered then
    pcall(listener.close, listener)
    return nil, { code = "gateway_listener_setup_failed", detail = tostring(register_error) }
  end
  io.write(string.format("[GATEWAY] Listening on %s:%d%s\n",
    host, port, tls and " (TLS)" or " (loopback only)"))
  io.flush()

  local approval_registry = require("agent.hooks.approval_backend")
  local previous_backends = approval_registry.snapshot()
  local gateway_backends = approvals.backends()
  if type(gateway_backends.tool) ~= "function" or type(gateway_backends.bash) ~= "function" then
    pcall(copas.removeserver, listener)
    pcall(listener.close, listener)
    return nil, { code = "gateway_approval_backend_unavailable" }
  end
  approval_registry.set_tool_backend(gateway_backends.tool)
  approval_registry.set_bash_backend(gateway_backends.bash)

  local success, loop_error = pcall(copas.loop)
  approval_registry.restore(previous_backends)
  state.running = false
  local active = runtime.active_run()
  if active then pcall(runtime.cancel, active.runId) end
  pcall(approvals.expire_all, "gateway_shutdown")
  pcall(pairing.expire_all)
  pcall(copas.removeserver, listener)
  pcall(listener.close, listener)
  if not success and not tostring(loop_error):lower():find("interrupt", 1, true) then
    return nil, { code = "gateway_loop_failed", detail = tostring(loop_error) }
  end
  return true
end

return M
