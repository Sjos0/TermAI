-- Execução de requests HTTP dentro de uma coroutine Copas.
local http = require("copas.http")
local ltn12 = require("ltn12")
local url = require("socket.url")
local tls = require("agent.api.copas_http.tls")
local M = {}

-- Envia request sem redirects; HTTPS exige cadeia e hostname válidos.
function M.execute(endpoint, headers, body, opts)
  opts = opts or {}
  local parsed = url.parse(endpoint or "")
  if not parsed or (parsed.scheme ~= "http" and parsed.scheme ~= "https") or not parsed.host then
    return nil, { code = "invalid_endpoint" }
  end
  local request_headers = {}
  for key, value in pairs(headers or {}) do request_headers[key] = value end
  local response_parts = {}
  local request = {
    url = endpoint, method = opts.method or (body and "POST" or "GET"),
    headers = request_headers, timeout = opts.timeout or 60, redirect = false,
    sink = opts.sink or ltn12.sink.table(response_parts),
    cafile = opts.cafile, capath = opts.capath,
  }
  if body then
    request.source = ltn12.source.string(body)
    request.headers["content-length"] = tostring(#body)
  end
  if parsed.scheme == "https" then request.create = tls.create(http, request) end
  local ok, accepted, status, response_headers, status_line = pcall(http.request, request)
  if not ok then
    local detail = tostring(accepted):lower()
    local code = (detail:find("tls", 1, true) or detail:find("certificate", 1, true)
      or detail:find("hostname", 1, true)) and "tls_verification_failed" or "network_error"
    return nil, { code = code }
  end
  if not accepted or not status then
    local detail = tostring(status or accepted or ""):lower()
    local code = (detail:find("tls", 1, true) or detail:find("certificate", 1, true)
      or detail:find("hostname", 1, true)) and "tls_verification_failed" or "network_error"
    return nil, { code = code }
  end
  return {
    status = tonumber(status), headers = response_headers or {},
    body = opts.sink and nil or table.concat(response_parts), statusLine = status_line,
  }
end

return M
