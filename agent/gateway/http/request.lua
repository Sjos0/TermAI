local M = {}
local limits = require("agent.gateway.http.limits")

local function trim_cr(value)
  return (value or ""):gsub("\r$", "")
end

local function decode_component(value)
  return (value:gsub("%+", " "):gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

function M.parse_target(target)
  local path, query = target:match("^([^?]*)%??(.*)$")
  if not path or path:sub(1, 1) ~= "/" then return nil end
  local params = {}
  for pair in query:gmatch("[^&]+") do
    local key, value = pair:match("^([^=]*)=(.*)$")
    if not key then key, value = pair, "" end
    key, value = decode_component(key), decode_component(value)
    if params[key] == nil then params[key] = value end
  end
  return path, params
end
local function read_line_limited(conn, maximum)
  local parts = {}
  for _ = 1, maximum + 1 do
    local byte, err = conn:receive(1)
    if not byte then return nil, err or "eof" end
    if byte == "\n" then return table.concat(parts) end
    parts[#parts + 1] = byte
  end
  return nil, "line_too_long"
end

function M.read_request(conn)
  local line, line_err = read_line_limited(conn, limits.MAX_REQUEST_LINE)
  if not line then return nil, "request_line_" .. tostring(line_err or "missing") end
  line = trim_cr(line)
  if #line == 0 or #line > limits.MAX_REQUEST_LINE then return nil, "invalid_request_line" end

  local method, target, version = line:match("^(%u+)%s+(%S+)%s+HTTP/(1%.[01])$")
  if not method then return nil, "invalid_request_line" end
  local path, query = M.parse_target(target)
  if not path or path:find("[%c]") then return nil, "invalid_request_target" end

  local headers, total, count = {}, 0, 0
  while true do
    local header_line, err = read_line_limited(conn, limits.MAX_HEADER_BYTES)
    if header_line == nil then return nil, "incomplete_headers_" .. tostring(err or "eof") end
    header_line = trim_cr(header_line)
    total = total + #header_line + 2
    if total > limits.MAX_HEADER_BYTES then return nil, "headers_too_large" end
    if header_line == "" then break end
    count = count + 1
    if count > limits.MAX_HEADERS then return nil, "too_many_headers" end
    local name, value = header_line:match("^([!#$%%&'*+%.%^_\x60|~%w%-]+):%s*(.*)$")
    if not name then return nil, "invalid_header" end
    name = name:lower()
    if headers[name] ~= nil then return nil, "duplicate_header" end
    headers[name] = value
  end

  if version == "1.1" and not headers.host then return nil, "host_required" end
  if headers["transfer-encoding"] then return nil, "transfer_encoding_unsupported" end
  local content_length = 0
  if headers["content-length"] then
    if not headers["content-length"]:match("^%d+$") then return nil, "invalid_content_length" end
    content_length = tonumber(headers["content-length"])
  end
  if content_length > limits.MAX_BODY_BYTES then return nil, "body_too_large" end

  local body = ""
  if content_length > 0 then
    local value, err, partial = conn:receive(content_length)
    body = value or partial or ""
    if #body ~= content_length then return nil, "incomplete_body_" .. tostring(err or "eof") end
  end
  return {
    method = method, path = path, query = query, version = version,
    headers = headers, body = body,
  }
end

function M.parse_json_body(json, request)
  if request.body == "" then return {} end
  local content_type = request.headers["content-type"] or ""
  local media_type = content_type:lower()
  if not (media_type:match("^application/json%s*$") or media_type:match("^application/json%s*;")) then
    return nil, "unsupported_media_type"
  end
  local ok, value = pcall(json.decode, request.body)
  if not ok or type(value) ~= "table" then return nil, "invalid_json" end
  return value
end

return M
