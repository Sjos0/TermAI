package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local ok, copas = pcall(require, "copas")
local socket_ok, socket = pcall(require, "socket")
local ssl_ok = pcall(require, "ssl")
if not ok or not socket_ok or not ssl_ok then
  print("copas_http_spec: SKIP (optional Gateway dependencies unavailable)")
  return
end
local client = require("agent.api.copas_http")
local tls = require("agent.api.copas_http.tls")
local ca_store = require("agent.api.copas_http.tls.ca_store")

-- CA discovery honors explicit configuration, then standard environment variables.
local env_cafile, env_capath = ca_store.resolve({}, {
  SSL_CERT_FILE = "/configured/ca-bundle.pem",
  SSL_CERT_DIR = "/configured/ca-directory",
}, function() return false end)
assert(env_cafile == "/configured/ca-bundle.pem", "SSL_CERT_FILE must be honored")
assert(env_capath == "/configured/ca-directory", "SSL_CERT_DIR must be honored")
local bundle_fallback = ca_store.resolve({}, {
  SSL_CERT_FILE = "", CURL_CA_BUNDLE = "/configured/curl-ca.pem",
}, function() return false end)
assert(bundle_fallback == "/configured/curl-ca.pem",
  "an empty SSL_CERT_FILE must not hide another configured CA bundle")
local requests_bundle = ca_store.resolve({}, {
  REQUESTS_CA_BUNDLE = "/configured/requests-ca.pem",
}, function() return false end)
assert(requests_bundle == "/configured/requests-ca.pem",
  "REQUESTS_CA_BUNDLE must be honored as a CA-file override")
local explicit_cafile, explicit_capath = ca_store.resolve({
  cafile = "/explicit/ca.pem", capath = "/explicit/certs",
}, {
  SSL_CERT_FILE = "/environment/ca.pem", SSL_CERT_DIR = "/environment/certs",
}, function() return false end)
assert(explicit_cafile == "/explicit/ca.pem" and explicit_capath == "/explicit/certs",
  "per-request CA configuration must override environment")
local discovered_cafile = ca_store.resolve({}, {}, function() return true end)
assert(type(discovered_cafile) == "string" and discovered_cafile ~= "",
  "a readable platform CA bundle must be discovered")
local missing_cafile, missing_capath = ca_store.resolve({}, {}, function() return false end)
assert(missing_cafile == nil and missing_capath == nil,
  "missing trust store must not be replaced with an insecure configuration")
local function read_request(raw)
  local conn = copas.wrap(raw)
  local line = conn:receive("*l")
  repeat local header = conn:receive("*l") until not header or header == ""
  return conn, line
end

local server = assert(socket.bind("127.0.0.1", 0))
local _, port = server:getsockname()
local completed, order = 0, {}
copas.addserver(server, function(raw)
  local conn, line = read_request(raw)
  if line and line:find("/slow", 1, true) then copas.sleep(0.2) end
  pcall(conn.send, conn, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
  conn:close()
end)
local function plain_request(path, label)
  copas.addthread(function()
    local response = assert(client.request("http://127.0.0.1:" .. port .. path, {}, nil))
    assert(response.status == 200 and response.body == "ok", "HTTP response mismatch")
    order[#order + 1], completed = label, completed + 1
  end)
end
plain_request("/slow", "slow")
plain_request("/fast", "fast")
while completed < 2 do copas.step() end
server:close()
assert(order[1] == "fast" and order[2] == "slow", "HTTP client must yield to concurrent requests")

local fake_cert = {
  extensions = function()
    return { ["2.5.29.17"] = { iPAddress = { "127.0.0.2" } } }
  end,
}
assert(client.hostname_matches(fake_cert, "127.0.0.2"), "matching IP SAN is accepted")
assert(not client.hostname_matches(fake_cert, "127.0.0.1"), "mismatched IP SAN is rejected")

local tmp_base = os.tmpname()
os.remove(tmp_base)
local key_path, cert_path = tmp_base .. ".key", tmp_base .. ".crt"
local redirect = package.config:sub(1, 1) == "\\" and ">NUL 2>&1" or ">/dev/null 2>&1"
local cert_cmd = string.format(
  "openssl req -x509 -newkey rsa:2048 -nodes -keyout %q -out %q -days 2 -subj %q -addext %q -addext %q -addext %q %s",
  key_path, cert_path, "/CN=TermAI Gateway Test", "basicConstraints=critical,CA:TRUE",
  "keyUsage=critical,digitalSignature,keyCertSign,cRLSign", "subjectAltName=IP:127.0.0.2", redirect)
local generated = os.execute(cert_cmd)
if generated ~= true and generated ~= 0 then
  print("copas_http_spec: TLS socket subtest skipped (OpenSSL CLI unavailable)")
  print("copas_http_spec: OK")
  return
end
local tls_server = assert(socket.bind("0.0.0.0", 0))
local _, tls_port = tls_server:getsockname()
local tls_params = {
  mode = "server", protocol = "any", key = key_path, certificate = cert_path,
  options = { "all", "no_sslv2", "no_sslv3", "no_tlsv1", "no_tlsv1_1" },
}
copas.addserver(tls_server, copas.handler(function(raw)
  local conn = copas.wrap(raw)
  conn:receive("*l")
  repeat local header = conn:receive("*l") until not header or header == ""
  pcall(conn.send, conn, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
  conn:close()
end, tls_params))
local tls_done = false
copas.addthread(function()
  local trusted = assert(client.request("https://127.0.0.2:" .. tls_port .. "/", {}, nil,
    { cafile = cert_path }))
  assert(trusted.status == 200 and trusted.body == "ok", "trusted TLS endpoint must pass")
  local untrusted, untrusted_err = client.request(
    "https://127.0.0.2:" .. tls_port .. "/", {}, nil)
  assert(untrusted == nil and untrusted_err.code == "tls_verification_failed",
    "system trust must not accept an untrusted self-signed certificate")
  local rejected, err = client.request("https://127.0.0.1:" .. tls_port .. "/", {}, nil,
    { cafile = cert_path })
  assert(rejected == nil and err.code == "tls_verification_failed",
    "hostname mismatch must fail closed")

  -- Exercise LuaSec's real OpenSSL hashed-directory lookup, not only option forwarding.
  local ca_dir = tmp_base .. ".capath"
  local mkdir_cmd = package.config:sub(1, 1) == "\\"
    and string.format("mkdir %q >NUL 2>&1", ca_dir)
    or string.format("mkdir -p %q >/dev/null 2>&1", ca_dir)
  local made_dir = os.execute(mkdir_cmd)
  assert(made_dir == true or made_dir == 0, "CA directory must be created")
  local source = assert(io.open(cert_path, "rb"))
  local pem = source:read("*a"); source:close()
  local ca_file = assert(io.open(ca_dir .. "/root-ca.pem", "wb"))
  assert(ca_file:write(pem)); ca_file:close()
  local rehash_cmd = string.format("openssl rehash %q %s", ca_dir, redirect)
  local rehashed = os.execute(rehash_cmd)
  assert(rehashed == true or rehashed == 0, "OpenSSL must hash the CA directory")
  local directory_trusted = assert(client.request(
    "https://127.0.0.2:" .. tls_port .. "/", {}, nil, { capath = ca_dir }))
  assert(directory_trusted.status == 200 and directory_trusted.body == "ok",
    "a hashed capath must establish a trusted TLS handshake")
  local invalid_capath, invalid_capath_err = client.request(
    "https://127.0.0.2:" .. tls_port .. "/", {}, nil,
    { capath = ca_dir .. ".missing" })
  assert(invalid_capath == nil and invalid_capath_err.code == "tls_verification_failed",
    "an invalid explicit capath must fail closed")
  os.remove(ca_dir .. "/root-ca.pem")
  os.execute(package.config:sub(1, 1) == "\\"
    and string.format("rmdir /S /Q %q >NUL 2>&1", ca_dir)
    or string.format("rm -rf %q >/dev/null 2>&1", ca_dir))
  tls_done = true
  tls_server:close()
end)
while not tls_done do copas.step() end
os.remove(key_path); os.remove(cert_path)
print("copas_http_spec: OK")
