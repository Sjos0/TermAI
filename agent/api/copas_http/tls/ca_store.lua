-- Descoberta e resolução das raízes confiáveis para LuaSec.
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
function M.resolve(request, env, file_exists)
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


return M
