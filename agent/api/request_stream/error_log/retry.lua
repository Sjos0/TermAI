local M = {}

-- Classify retryable HTTP/provider failures; TLS identity errors fail closed.
function M.should_retry(reason, body, http_status)
  local detail = tostring(reason or ""):lower()
  if detail:find("tls_verification_failed", 1, true)
    or detail:find("certificate hostname mismatch", 1, true) then return false, nil end
  local text = tostring(reason or "") .. "\n" .. tostring(body or "")
  local code = text:match("status[=:][ ]*(%d%d%d)")
    or text:match("%[(%d%d%d)%]")
    or text:match("HTTP[ ]*(%d%d%d)")
    or text:match("\"status\":[ ]*(%d%d%d)")
    or text:match("\"code\":[ ]*(%d%d%d)")
    or text:match("code[=:][ ]*(%d%d%d)")
    or text:match("code[ ]*(%d%d%d)")
  code = tonumber(http_status) or tonumber(code)
  if not code then return true, nil end
  if code >= 300 and code < 400 then return false, code end
  if code == 400 or code == 401 or code == 403 or code == 404
    or code == 410 or code == 422 then return false, code end
  if code == 408 or code == 409 or code == 425 or code == 429 or code >= 500 then
    return true, code
  end
  if code >= 400 then return false, code end
  return true, code
end

return M
