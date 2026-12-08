local M = {}

-- Build the legacy curl authentication fragment for the interactive path.
function M.build_auth(active)
  local style = active.auth_style or "bearer"
  if style == "bearer" and active.api_key and active.api_key ~= "" then
    return ' -H "Authorization: Bearer ' .. active.api_key .. '"'
  elseif style == "x-goog-api-key" and active.api_key and active.api_key ~= "" then
    return ' -H "x-goog-api-key: ' .. active.api_key .. '"'
  end
  return ""
end

-- Build structured HTTP headers and reject CR/LF before a key enters a header.
function M.build_headers(active)
  local headers = { ["Content-Type"] = "application/json" }
  local key = tostring(active.api_key or "")
  if key:find("[\r\n]") then return nil, "invalid_api_key_header" end
  local style = active.auth_style or "bearer"
  if key ~= "" and style == "bearer" then
    headers.Authorization = "Bearer " .. key
  elseif key ~= "" and style == "x-goog-api-key" then
    headers["x-goog-api-key"] = key
  end
  return headers
end

-- Redact API keys embedded in provider query strings before logging.
function M.redact_endpoint(endpoint)
  return tostring(endpoint or ""):gsub("([?&]key=)[^&]+", "%1[REDACTED]")
end

-- Remove a known secret from diagnostic text without changing other content.
function M.redact_secret(value, secret)
  local text = tostring(value or "")
  if not secret or secret == "" then return text end
  local pattern = tostring(secret):gsub("([^%w])", "%%%1")
  return (text:gsub(pattern, "[REDACTED]"))
end

return M
