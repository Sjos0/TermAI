-- Politica Tailscale-first e isolamento multiusuario por tailnet (Lua 5.1/5.4).
-- Caminho principal: rede privada Tailscale sem codigo de pareamento.
-- Fallback: codigo de pareamento fora da tailnet (fluxo existente preservado).

local addr = require("agent.gateway.tailscale_address")

local M = {}

local function non_empty(v)
  return type(v) == "string" and v:match("%S") ~= nil
end

function M.authorize(req, opts)
  req = req or {}
  opts = opts or {}

  if req.require_tls ~= false and type(req.scheme) == "string" and req.scheme:lower() ~= "https" then
    return { allowed = false, status = 426, reason = "tls_required", code_required = false }
  end
  if req.tls_verified == false then
    return { allowed = false, status = 495, reason = "tls_cert_invalid", code_required = false }
  end

  if addr.is_trusted_source_ip(req.source_ip) then
    local tailnet_id = non_empty(req.tailnet_id) and req.tailnet_id or opts.default_tailnet_id
    if not non_empty(tailnet_id) then
      return { allowed = false, status = 403, reason = "tailnet_id_required", code_required = false }
    end
    if type(opts.allowed_tailnets) == "table" and not opts.allowed_tailnets[tailnet_id] then
      return { allowed = false, status = 403, reason = "tailnet_not_allowed", code_required = false }
    end
    return {
      allowed = true,
      status = 200,
      mode = "tailscale",
      code_required = false,
      tailnet_id = tailnet_id,
    }
  end

  if not non_empty(req.pairing_code) then
    return { allowed = false, status = 403, reason = "outside_tailnet", code_required = true }
  end

  if type(opts.verify_fallback_code) == "function"
     and opts.verify_fallback_code(req.pairing_code, req.tailnet_id) then
    return {
      allowed = true,
      status = 200,
      mode = "fallback_code",
      code_required = true,
      tailnet_id = req.tailnet_id,
    }
  end

  return { allowed = false, status = 403, reason = "invalid_fallback_code", code_required = true }
end

function M.safe_log_event(decision)
  decision = decision or {}
  return {
    allowed = decision.allowed == true,
    status = decision.status,
    mode = decision.mode,
    reason = decision.reason,
    code_required = decision.code_required == true,
    tailnet_id = decision.tailnet_id,
  }
end

local function bucket(store, tailnet_id)
  if not non_empty(tailnet_id) then return nil end
  local b = store[tailnet_id]
  if not b then
    b = { servers = {}, devices = {}, sessions = {} }
    store[tailnet_id] = b
  end
  return b
end

local function copy_map(src)
  local out = {}
  if not src then return out end
  for k, v in pairs(src) do out[k] = v end
  return out
end

function M.new_registry()
  local store = {}
  local reg = {}

  function reg.register_server(tailnet_id, server_id, meta)
    local b = bucket(store, tailnet_id)
    if not b or not non_empty(server_id) then return false, "invalid_args" end
    b.servers[server_id] = meta or true
    return true
  end

  function reg.register_device(tailnet_id, device_id, meta)
    local b = bucket(store, tailnet_id)
    if not b or not non_empty(device_id) then return false, "invalid_args" end
    b.devices[device_id] = meta or true
    return true
  end

  function reg.create_session(tailnet_id, session_id, device_id)
    local b = bucket(store, tailnet_id)
    if not b or not non_empty(session_id) or not non_empty(device_id) then
      return false, "invalid_args"
    end
    if not b.devices[device_id] then return false, "device_not_in_tailnet" end
    b.sessions[session_id] = { device_id = device_id, tailnet_id = tailnet_id }
    return true
  end

  function reg.list_servers(tailnet_id)
    return copy_map(store[tailnet_id] and store[tailnet_id].servers)
  end

  function reg.list_devices(tailnet_id)
    return copy_map(store[tailnet_id] and store[tailnet_id].devices)
  end

  function reg.get_session(requester_tailnet_id, session_id)
    local b = store[requester_tailnet_id]
    if not b or not b.sessions[session_id] then return nil, "cross_tailnet_or_missing" end
    return b.sessions[session_id]
  end

  function reg.revoke_device(requester_tailnet_id, owner_tailnet_id, device_id)
    if not non_empty(requester_tailnet_id) or requester_tailnet_id ~= owner_tailnet_id then
      return false, 403, "cross_tailnet"
    end
    local b = store[owner_tailnet_id]
    if not b or not b.devices[device_id] then return false, 404, "device_not_found" end
    b.devices[device_id] = nil
    for sid, sess in pairs(b.sessions) do
      if sess.device_id == device_id then b.sessions[sid] = nil end
    end
    return true, 200, "revoked"
  end

  return reg
end

return M
