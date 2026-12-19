-- Validação TLS do cliente HTTP: cadeia confiável e identidade do host.
local socket = require("socket")
local url = require("socket.url")
local M = {}

local ca_store = require("agent.api.copas_http.tls.ca_store")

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
  local cafile, capath = ca_store.resolve(request)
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
