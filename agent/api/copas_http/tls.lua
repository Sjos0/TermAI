-- Validação TLS do cliente HTTP: cadeia confiável e identidade do host.
local socket = require("socket")
local url = require("socket.url")
local M = {}

local function environment()
  local values = {}
  for _, name in ipairs({
    "SSL_CERT_FILE", "SSL_CERT_DIR", "CURL_CA_BUNDLE",
    "REQUESTS_CA_BUNDLE", "PREFIX", "OPENSSL_DIR",
  }) do
    values[name] = os.getenv(name)
  end
  return values
end
local function first_nonempty(...)
  for i = 1, select("#", ...) do
    local value = select(i, ...)
    if type(value) == "string" and value ~= "" then return value end
  end
end

local function readable_file(path)
  if type(path) ~= "string" or path == "" then return false end
  local file = io.open(path, "rb")
  if not file then return false end
  file:close()
  return true
end

local function system_ca_files(env)
  local candidates = {}
  local function add(path)
    if type(path) == "string" and path ~= "" then candidates[#candidates + 1] = path end
  end
  if package.config:sub(1, 1) == string.char(92) then
    add(env.OPENSSL_DIR and (env.OPENSSL_DIR .. string.char(92) .. "cert.pem"))
    add([[C:\Program Files\Common Files\SSL\cert.pem]])
    add([[C:\Program Files\OpenSSL-Win64\bin\cert.pem]])
    add([[C:\Program Files\OpenSSL\bin\cert.pem]])
    add([[C:\OpenSSL-Win64\bin\cert.pem]])
  else
    add(env.PREFIX and (env.PREFIX .. "/etc/tls/cert.pem"))
    add("/etc/ssl/certs/ca-certificates.crt")
    add("/etc/pki/tls/certs/ca-bundle.crt")
    add("/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem")
    add("/etc/ssl/ca-bundle.pem")
    add("/etc/ssl/cert.pem")
    add("/usr/local/share/certs/ca-root-nss.crt")
    add("/opt/homebrew/etc/openssl@3/cert.pem")
    add("/usr/local/etc/openssl@3/cert.pem")
    add("/usr/local/etc/openssl/cert.pem")
  end
  if env.OPENSSL_DIR then
    add(env.OPENSSL_DIR .. "/cert.pem")
    add(env.OPENSSL_DIR .. "/certs/ca-bundle.crt")
  end
  return candidates
end
-- Resolve as raízes confiáveis sem relaxar a validação de peer ou hostname.
-- Caminhos explícitos e variáveis de ambiente precedem os bundles da plataforma.
function M.resolve_ca(request, env, file_exists)
  request = request or {}
  env = env or environment()
  file_exists = file_exists or readable_file
  local cafile = request.cafile
  local capath = request.capath
  if type(cafile) ~= "string" or cafile == "" then
    cafile = first_nonempty(env.SSL_CERT_FILE, env.CURL_CA_BUNDLE, env.REQUESTS_CA_BUNDLE)
    if not cafile then
      for _, candidate in ipairs(system_ca_files(env)) do
        if file_exists(candidate) then
          cafile = candidate
          break
        end
      end
    end
  end
  if type(capath) ~= "string" or capath == "" then capath = first_nonempty(env.SSL_CERT_DIR) end
  if type(capath) ~= "string" or capath == "" then capath = nil end
  if type(cafile) ~= "string" or cafile == "" then cafile = nil end
  return cafile, capath
end

local function is_ip(host)
  return host:find(":", 1, true) ~= nil or host:match("^%d+%.%d+%.%d+%.%d+$") ~= nil
end

local function dns_match(pattern, host)
  pattern = pattern:lower():gsub("%.$", "")
  host = host:lower():gsub("%.$", "")
  if pattern:sub(1, 2) ~= "*." then return pattern == host end
  local suffix = pattern:sub(2)
  local prefix = host:sub(1, #host - #suffix)
  return #prefix > 0 and host:sub(-#suffix) == suffix
    and not prefix:find(".", 1, true)
end

-- Confere IP/DNS contra SAN e usa CN apenas quando SAN não existe.
function M.hostname_matches(cert, host)
  if not cert or type(host) ~= "string" then return false end
  host = host:gsub("^%[(.*)%]$", "%1")
  local san = (cert:extensions() or {})["2.5.29.17"]
  if san then
    local names = is_ip(host) and (san.iPAddress or {}) or (san.dNSName or {})
    for _, name in ipairs(names) do
      if is_ip(host) then
        local expected, actual = socket.dns.toip(host), socket.dns.toip(name)
        if (expected and actual and expected == actual) or name == host then return true end
      elseif dns_match(name, host) then return true end
    end
    return false
  end
  if is_ip(host) then return false end
  for _, entry in ipairs(cert:subject() or {}) do
    if entry.name == "commonName" and dns_match(entry.value, host) then return true end
  end
  return false
end

-- Cria socket Copas que exige validação de cadeia e hostname antes do HTTP.
function M.create(http, request)
  local cafile, capath = M.resolve_ca(request)
  request.sslparams = {
    wrap = {
      protocol = "any", verify = "peer",
      options = { "all", "no_sslv2", "no_sslv3", "no_tlsv1", "no_tlsv1_1" },
      cafile = cafile, capath = capath,
    },
  }
  local create = http.getcreatefunc(request)
  return function(req)
    local parsed = url.parse(req.url)
    local conn = create(req)
    if parsed and parsed.scheme == "https" then
      local handshake = conn.dohandshake
      conn.dohandshake = function(self, params)
        handshake(self, params)
        local cert = self.socket:getpeercertificate()
        if not M.hostname_matches(cert, parsed.host) then
          error("TLS certificate hostname mismatch")
        end
        return self
      end
    end
    return conn
  end
end

return M
