-- Public facade for the Remote Control HTTP transport.
local request = require("agent.gateway.http.request")
local client = require("agent.gateway.http.client")
local dispatch = require("agent.gateway.http.dispatch")
local server = require("agent.gateway.http.server")

return {
  read_request = request.read_request,
  parse_target = request.parse_target,
  handle_client = client.handle_client,
  dispatch = dispatch,
  is_loopback = server.is_loopback,
  validate_options = server.validate_options,
  tls_options = server.tls_options,
  start = server.start,
}
