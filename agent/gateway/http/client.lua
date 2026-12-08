local M = {}
local request_parser = require("agent.gateway.http.request")
local response = require("agent.gateway.http.response")
local dispatch_request = require("agent.gateway.http.dispatch")
local limits = require("agent.gateway.http.limits")

function M.handle_client(raw, modules, ctx, state)
  state.connections = state.connections + 1
  if state.connections > limits.MAX_CONNECTIONS then
    state.connections = state.connections - 1
    local conn = modules.copas.wrap(raw)
    response.send_error(conn, modules.json, 503, "gateway_capacity")
    pcall(conn.close, conn)
    return
  end
  local conn = modules.copas.wrap(raw)
  pcall(conn.settimeout, conn, 15)
  local ok, request, request_error = pcall(request_parser.read_request, conn)
  if not ok then
    response.send_error(conn, modules.json, 400, "malformed_request")
  elseif not request then
    local status = request_error == "body_too_large" and 413 or 400
    response.send_error(conn, modules.json, status, request_error or "malformed_request")
  else
    local success, result = pcall(dispatch_request, conn, request, modules, ctx, state)
    if not success then
      modules.log("gateway_request_failed", tostring(result))
      response.send_error(conn, modules.json, 500, "internal_error")
    end
  end
  pcall(conn.close, conn)
  state.connections = state.connections - 1
end

return M
