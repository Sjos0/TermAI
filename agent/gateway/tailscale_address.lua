-- Validador de enderecos Tailscale / MagicDNS e IPs privados (Lua 5.1/5.4).
-- Sem dependencias externas e sem desabilitar verificacao TLS.

local M = {}

local function trim(s)
  return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function is_valid_octet(n)
  return n ~= nil and n >= 0 and n <= 255
end

function M.is_ipv4_tailscale(ip)
  if type(ip) ~= "string" then return false end
  local a, b, c, d = ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return false end
  a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
  if not (is_valid_octet(a) and is_valid_octet(b) and is_valid_octet(c) and is_valid_octet(d)) then
    return false
  end
  return a == 100 and b >= 64 and b <= 127
end

function M.is_ipv6_tailscale(ip)
  if type(ip) ~= "string" then return false end
  local clean = ip:lower():gsub("^%[", ""):gsub("%]$", "")
  if not clean:match("^fd7a:115c:a1e0:[0-9a-f:]*$") then
    return false
  end
  return #clean > 15 and not clean:find(":::", 1, true)
end

function M.is_loopback(host)
  if type(host) ~= "string" then return false end
  local clean = host:lower():gsub("^%[", ""):gsub("%]$", "")
  if clean == "localhost" or clean == "::1" then return true end
  local a, b, c, d = clean:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return false end
  a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
  return a == 127 and is_valid_octet(b) and is_valid_octet(c) and is_valid_octet(d)
end

local function is_valid_label(label)
  if #label < 1 or #label > 63 then return false end
  if label:sub(1, 1) == "-" or label:sub(-1) == "-" then return false end
  return label:match("^[a-z0-9-]+$") ~= nil
end

function M.is_magic_dns(host)
  if type(host) ~= "string" then return false end
  local h = host:lower()
  if not h:match("%.ts%.net$") then return false end
  local labels = {}
  for part in h:gmatch("[^.]+") do
    if not is_valid_label(part) then return false end
    labels[#labels + 1] = part
  end
  return #labels >= 3 and labels[#labels - 1] == "ts" and labels[#labels] == "net"
end

function M.extract_tailnet_id(host)
  if not M.is_magic_dns(host) then return nil end
  local h = host:lower()
  local tailnet = h:match("%.([^.]+%.ts%.net)$")
  return tailnet
end

function M.is_trusted_source_ip(ip)
  return M.is_ipv4_tailscale(ip) or M.is_ipv6_tailscale(ip) or M.is_loopback(ip)
end

local function split_host_port(authority)
  if authority:sub(1, 1) == "[" then
    local host, rest = authority:match("^%[([^%]]+)%](.*)$")
    if not host then return nil, nil, "invalid_host" end
    if rest == "" then return host, nil, nil end
    local port_str = rest:match("^:(%d+)$")
    if not port_str then return nil, nil, "invalid_port" end
    return host, tonumber(port_str), nil
  end
  local host, port_str = authority:match("^([^:]+):(%d+)$")
  if host then return host, tonumber(port_str), nil end
  if authority:find(":", 1, true) then return nil, nil, "invalid_port" end
  return authority, nil, nil
end

function M.parse_endpoint(raw)
  local s = trim(raw)
  if s == "" then return { ok = false, err = "empty_url" } end
  if s:find("%s") then return { ok = false, err = "invalid_url" } end
  if s:find("@", 1, true) then return { ok = false, err = "userinfo_not_allowed" } end
  if s:find("?", 1, true) or s:find("#", 1, true) then
    return { ok = false, err = "query_or_fragment_not_allowed" }
  end
  local scheme, rest = s:match("^([a-zA-Z][a-zA-Z0-9+.-]*)://(.+)$")
  if not scheme then return { ok = false, err = "missing_scheme" } end
  if scheme:lower() ~= "https" then return { ok = false, err = "scheme_not_https" } end
  local authority, path = rest:match("^([^/]+)(.*)$")
  if not authority then return { ok = false, err = "invalid_url" } end
  if path ~= "" and path ~= "/" then return { ok = false, err = "path_not_allowed" } end
  local host, port, split_err = split_host_port(authority)
  if split_err then return { ok = false, err = split_err } end
  if port and (port < 1 or port > 65535) then
    return { ok = false, err = "invalid_port" }
  end
  local kind, tailnet_id = nil, nil
  local norm_host = host:lower()
  if M.is_magic_dns(norm_host) then
    kind = "magic_dns"
    tailnet_id = M.extract_tailnet_id(norm_host)
  elseif M.is_ipv4_tailscale(norm_host) then
    kind = "tailscale_ipv4"
  elseif M.is_ipv6_tailscale(norm_host) then
    kind = "tailscale_ipv6"
  elseif M.is_loopback(norm_host) then
    kind = "loopback"
  else
    return { ok = false, err = "not_tailnet_host" }
  end
  local formatted_host = norm_host:find(":", 1, true) and ("[" .. norm_host .. "]") or norm_host
  local norm_url = "https://" .. formatted_host .. (port and (":" .. tostring(port)) or "")
  return {
    ok = true,
    url = norm_url,
    host = norm_host,
    port = port,
    kind = kind,
    tailnet_id = tailnet_id,
  }
end

return M
