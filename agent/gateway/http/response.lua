local M = {}
local STATUS = {
  [200] = "OK", [202] = "Accepted", [204] = "No Content",
  [400] = "Bad Request", [401] = "Unauthorized", [403] = "Forbidden",
  [404] = "Not Found", [405] = "Method Not Allowed", [409] = "Conflict",
  [413] = "Payload Too Large", [415] = "Unsupported Media Type",
  [429] = "Too Many Requests", [500] = "Internal Server Error",
  [503] = "Service Unavailable",
}

function M.json_encode(json, value)
  local ok, encoded = pcall(json.encode, value)
  if not ok or type(encoded) ~= "string" then return nil end
  return encoded
end

function M.send_raw(conn, data)
  local ok, sent, err = pcall(conn.send, conn, data)
  return ok and sent ~= nil, err
end

function M.send_response(conn, json, status, value, extra_headers)
  local body = value == nil and "" or M.json_encode(json, value)
  if body == nil then
    status, body = 500, '{"error":{"code":"response_encoding_failed"}}'
  end
  local headers = {
    "HTTP/1.1 " .. tostring(status) .. " " .. (STATUS[status] or "Error"),
    "Content-Type: application/json; charset=utf-8",
    "Content-Length: " .. #body,
    "Cache-Control: no-store",
    "X-Content-Type-Options: nosniff",
    "Connection: close",
  }
  for key, value_header in pairs(extra_headers or {}) do
    headers[#headers + 1] = key .. ": " .. value_header
  end
  headers[#headers + 1] = ""
  headers[#headers + 1] = body
  return M.send_raw(conn, table.concat(headers, "\r\n"))
end

function M.send_error(conn, json, status, code, message)
  local error_value = { error = { code = code } }
  if message then error_value.error.message = message end
  local headers
  if status == 401 then headers = { ["WWW-Authenticate"] = 'Bearer realm="TermAI Gateway"' }
  elseif status == 429 then headers = { ["Retry-After"] = "60" } end
  return M.send_response(conn, json, status, error_value, headers)
end

return M
