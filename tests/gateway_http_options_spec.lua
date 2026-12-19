package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local server = require("agent.gateway.http_server")
local ok, options = server.validate_options({})
assert(ok and options.host == "127.0.0.1" and options.port == 8765, "loopback defaults are safe")
assert(server.validate_options({ host = "::1", port = 9999 }), "IPv6 loopback is allowed")
local external, external_error = server.validate_options({ host = "0.0.0.0", port = 8765 })
assert(not external and external_error.code == "tls_required_for_non_loopback_bind", "external bind fails closed without TLS")
local secured, secured_options = server.validate_options({
  host = "0.0.0.0", port = 8765, cert = "/tmp/cert.pem", key = "/tmp/key.pem",
})
assert(secured and secured_options.host == "0.0.0.0", "external bind requires and accepts both TLS files")
local tls = assert(server.tls_options({ host = "0.0.0.0", cert = "/tmp/cert.pem", key = "/tmp/key.pem" }))
assert(tls.mode == "server" and tls.protocol == "any" and tls.certificate == "/tmp/cert.pem",
  "external listener uses LuaSec server TLS with the configured certificate")
assert(server.tls_options({ host = "127.0.0.1" }) == nil, "loopback listener does not enable TLS")
local no_key, no_key_error = server.validate_options({ host = "0.0.0.0", cert = "/tmp/cert.pem" })
assert(not no_key and no_key_error.code == "tls_certificate_and_key_required_together", "partial TLS configuration is rejected")
local invalid_port, invalid_port_error = server.validate_options({ port = 70000 })
assert(not invalid_port and invalid_port_error.code == "invalid_gateway_port", "invalid ports are rejected")
print("gateway_http_options_spec: OK")
