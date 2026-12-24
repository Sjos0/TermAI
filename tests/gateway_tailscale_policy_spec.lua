package.path = "./?.lua;" .. package.path

local addr = require("agent.gateway.tailscale_address")
local policy = require("agent.gateway.tailscale_policy")

-- 1. MagicDNS valido e normalizacao
local r = addr.parse_endpoint("HTTPS://Moto.MinhaRede.ts.net:8765/")
assert(r.ok == true, "MagicDNS valido deve ser aceito")
assert(r.url == "https://moto.minharede.ts.net:8765", "URL deve ser normalizada")
assert(r.kind == "magic_dns", "kind deve ser magic_dns")
assert(r.tailnet_id == "minharede.ts.net", "tailnet_id deve ser extraido")

local r_no_port = addr.parse_endpoint("https://host-01.tailnet-abc.ts.net")
assert(r_no_port.ok == true and r_no_port.port == nil, "MagicDNS sem porta deve ser aceito")

-- 2. Rejeicoes de seguranca e formato
assert(addr.parse_endpoint("http://moto.minharede.ts.net").err == "scheme_not_https")
assert(addr.parse_endpoint("https://example.com").err == "not_tailnet_host")
assert(addr.parse_endpoint("https://user:pass@moto.minharede.ts.net").err == "userinfo_not_allowed")
assert(addr.parse_endpoint("https://moto.minharede.ts.net?x=1").err == "query_or_fragment_not_allowed")
assert(addr.parse_endpoint("https://moto.minharede.ts.net#frag").err == "query_or_fragment_not_allowed")
assert(addr.parse_endpoint("https://moto.minharede.ts.net/api").err == "path_not_allowed")
assert(addr.parse_endpoint("https://moto.minharede.ts.net:70000").err == "invalid_port")
assert(addr.parse_endpoint("https://bad-.minharede.ts.net").err == "not_tailnet_host")
assert(addr.parse_endpoint("").err == "empty_url")

-- 3. Limites IPv4 Tailscale 100.64.0.0/10
assert(addr.is_ipv4_tailscale("100.64.0.1") == true)
assert(addr.is_ipv4_tailscale("100.127.255.254") == true)
assert(addr.is_ipv4_tailscale("100.63.255.255") == false)
assert(addr.is_ipv4_tailscale("100.128.0.0") == false)
assert(addr.is_ipv4_tailscale("192.168.1.10") == false)
assert(addr.parse_endpoint("https://100.64.10.5:8765").kind == "tailscale_ipv4")

-- 4. IPv6 Tailscale e loopback
assert(addr.is_ipv6_tailscale("fd7a:115c:a1e0::1") == true)
assert(addr.is_ipv6_tailscale("2001:db8::1") == false)
assert(addr.parse_endpoint("https://[fd7a:115c:a1e0::1]:8765").kind == "tailscale_ipv6")
assert(addr.parse_endpoint("https://127.0.0.1:8765").kind == "loopback")
assert(addr.parse_endpoint("https://[::1]:8765").kind == "loopback")
assert(addr.parse_endpoint("https://localhost:8765").kind == "loopback")

-- 5. Caminho principal sem codigo na tailnet
local d_ok = policy.authorize({
  source_ip = "100.64.1.20",
  tailnet_id = "alice.ts.net",
  scheme = "https",
  tls_verified = true,
}, {
  allowed_tailnets = { ["alice.ts.net"] = true },
})
assert(d_ok.allowed == true and d_ok.mode == "tailscale" and d_ok.code_required == false)

-- 6. Tailnet nao autorizada
local d_deny = policy.authorize({
  source_ip = "100.64.1.20",
  tailnet_id = "mallory.ts.net",
  scheme = "https",
  tls_verified = true,
}, {
  allowed_tailnets = { ["alice.ts.net"] = true },
})
assert(d_deny.allowed == false and d_deny.status == 403 and d_deny.reason == "tailnet_not_allowed")

-- 7. TLS obrigatorio e certificado invalido nunca ignorado
local d_http = policy.authorize({ source_ip = "100.64.1.20", tailnet_id = "alice.ts.net", scheme = "http" })
assert(d_http.allowed == false and d_http.status == 426 and d_http.reason == "tls_required")

local d_cert = policy.authorize({
  source_ip = "100.64.1.20",
  tailnet_id = "alice.ts.net",
  scheme = "https",
  tls_verified = false,
})
assert(d_cert.allowed == false and d_cert.status == 495 and d_cert.reason == "tls_cert_invalid")

-- 8. Fora da tailnet: exige codigo fallback
local d_pub_no_code = policy.authorize({ source_ip = "203.0.113.10", scheme = "https", tls_verified = true })
assert(d_pub_no_code.allowed == false and d_pub_no_code.status == 403 and d_pub_no_code.reason == "outside_tailnet")

local function verify_code(code)
  return code == "123456"
end
local d_pub_ok = policy.authorize({
  source_ip = "203.0.113.10",
  scheme = "https",
  tls_verified = true,
  pairing_code = "123456",
  tailnet_id = "alice.ts.net",
}, { verify_fallback_code = verify_code })
assert(d_pub_ok.allowed == true and d_pub_ok.mode == "fallback_code" and d_pub_ok.code_required == true)

local d_pub_bad = policy.authorize({
  source_ip = "203.0.113.10",
  scheme = "https",
  tls_verified = true,
  pairing_code = "000000",
}, { verify_fallback_code = verify_code })
assert(d_pub_bad.allowed == false and d_pub_bad.status == 403 and d_pub_bad.reason == "invalid_fallback_code")

-- 9. Isolamento multiusuario por tailnet
local reg = policy.new_registry()
assert(reg.register_server("alice.ts.net", "srv-a", { name = "Alice PC" }) == true)
assert(reg.register_server("bob.ts.net", "srv-b", { name = "Bob PC" }) == true)
assert(reg.register_device("alice.ts.net", "dev-a1", { label = "Moto" }) == true)
assert(reg.create_session("bob.ts.net", "sess-x", "dev-a1") == false)
assert(reg.create_session("alice.ts.net", "sess-a1", "dev-a1") == true)
assert(reg.list_servers("bob.ts.net")["srv-a"] == nil)
assert(reg.get_session("bob.ts.net", "sess-a1") == nil)
assert(reg.get_session("alice.ts.net", "sess-a1") ~= nil)

-- 10. Revogacao cross-tailnet negada e mesma tailnet em cascata
local ok_cross, status_cross, reason_cross = reg.revoke_device("bob.ts.net", "alice.ts.net", "dev-a1")
assert(ok_cross == false and status_cross == 403 and reason_cross == "cross_tailnet")
local ok_own, status_own = reg.revoke_device("alice.ts.net", "alice.ts.net", "dev-a1")
assert(ok_own == true and status_own == 200)
assert(reg.list_devices("alice.ts.net")["dev-a1"] == nil)
assert(reg.get_session("alice.ts.net", "sess-a1") == nil)

-- 11. Log sanitizado nao inclui codigo ou segredos
local sanitized = policy.safe_log_event({
  allowed = true,
  status = 200,
  mode = "fallback_code",
  code_required = true,
  tailnet_id = "alice.ts.net",
  pairing_code = "123456",
  token = "secret",
})
assert(sanitized.pairing_code == nil and sanitized.token == nil)

print("gateway_tailscale_policy_spec: OK")
