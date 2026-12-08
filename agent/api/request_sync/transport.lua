local M = {}

-- Send through Copas in headless mode and preserve curl for the interactive path.
function M.send(ctx, payload, rcfg, utils)
  if ctx.gateway_headless then
    local headers, header_error = utils.build_headers(ctx.active)
    if not headers then return "", nil, header_error end
    local response, request_error = require("agent.api.copas_http").request(
      ctx.active.endpoint, headers, payload, { timeout = rcfg.timeout })
    if response then return response.body or "", response.status, nil end
    return "", nil, request_error and request_error.code or "network_error"
  end

  local tmp_path = utils.make_tmp_path()
  local file = io.open(tmp_path, "w")
  if not file then return "", nil, "temporary_payload_write_failed" end
  file:write(payload)
  file:close()
  local cmd = string.format(
    'curl -s --max-time %d --speed-time %d --speed-limit 1 -X POST "%s"%s'
    .. ' -H "Content-Type: application/json" -d @%s 2>/dev/null',
    rcfg.timeout, rcfg.idle_timeout, ctx.active.endpoint,
    utils.build_auth(ctx.active), tmp_path)
  local ok, handle = pcall(io.popen, cmd)
  if not ok or not handle then os.remove(tmp_path); return "", nil, "curl_execution_failed" end
  local body = handle:read("*a") or ""
  local closed = handle:close()
  os.remove(tmp_path)
  if not closed then return body, nil, "curl_execution_failed" end
  return body, nil, nil
end

return M
