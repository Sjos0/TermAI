-- Uma tentativa de stream: payload tmp, curl/buffer, consumo SSE e pós-processo.
local M = {}

function M.write_payload(tmp_path, pl)
  local tmp = io.open(tmp_path, "w")
  if not tmp then return false end
  tmp:write(pl)
  tmp:close()
  return true
end

function M.build_cmd(rcfg, ctx, utils, auth, tmp_path)
  if rcfg.request_mode == "buffer" then
    local wt = (rcfg.wait_timeout > 0) and rcfg.wait_timeout or 25
    return string.format(
      'sh %s/tools/timeout_wrapper.sh %d %d "%s" "%s" "%s" %s',
      utils.BASE, rcfg.timeout, wt, ctx.active.endpoint,
      ctx.active.auth_style or "", ctx.active.api_key or "", tmp_path)
  end
  return string.format(
    'curl -s -N --max-time %d --speed-time %d --speed-limit 1 -X POST "%s"%s'
    .. ' -H "Content-Type: application/json" -d @%s 2>/dev/null',
    rcfg.timeout, rcfg.idle_timeout, ctx.active.endpoint, auth, tmp_path)
end

function M.new_consumer(ctx, deps)
  return require("agent.api.request_stream.streamer.sse_consumer").new(ctx, deps)
end

function M.consume(h, ctx, deps)
  local consumer = M.new_consumer(ctx, deps)
  local ok_stream, stream_err = pcall(function()
    for line in h:lines() do
      local ok = consumer:feed(line .. "\n")
      if not ok or consumer.done_received or consumer.error_reason then break end
    end
  end)
  local result = consumer:finish()
  if not ok_stream and not result.error_reason then
    result.error_reason = "erro interno no streaming: " .. tostring(stream_err)
  end
  return result
end

function M.pack_success(ctx, deps, result, close_ok)
  local ui, thinking_parser, tool_parser, utils =
    deps.ui, deps.thinking_parser, deps.tool_parser, deps.utils
  thinking_parser.flush(ui.stream_reasoning, ui.stream_token)
  local full, reasoning = ui.stream_end()
  for i, tc in ipairs(result.tc_acc) do
    if not tc.id or tc.id == "" then
      tc.id = "tc_" .. i .. "_" .. os.time()
    end
  end
  local tc_valid = tool_parser.filter(result.tc_acc)
  local tool_calls = tool_parser.parse(tc_valid)
  return full, reasoning, tc_valid, tool_calls,
    result.done_received or close_ok == true, result.stream_fresh
end

function M.handle_failure(ctx, deps, key_rotation, attempt, rcfg, body, error_reason, response_status)
  local ui, utils, error_log = deps.ui, deps.utils, deps.error_log
  ui.stream_end()
  if not error_reason then
    error_reason = error_log.extract_from_body(body:gsub("%s+$", ""))
  end
  local last_error = key_rotation.redact_secret(
    utils, error_reason or "Sem resposta do servidor", ctx.active.api_key)
  local retryable, parsed_status = true, nil
  if error_log.should_retry then
    retryable, parsed_status = error_log.should_retry(last_error, body, response_status)
  end
  local http_status = response_status or parsed_status
  if http_status then last_error = last_error .. " (HTTP " .. tostring(http_status) .. ")" end
  local endpoint_label = key_rotation.endpoint_label(ctx.active, utils)
  error_log.record(attempt, rcfg.max_retries, endpoint_label, last_error,
    key_rotation.redact_secret(utils, body, ctx.active and ctx.active.api_key))
  return last_error, retryable
end

function M.wait_retry(ctx, ui, utils, attempt, rcfg, last_error)
  local wait = utils.wait_time(attempt, rcfg)
  if not ctx.gateway_headless then
    ui.kill_spinner()
    ui.show_retry(attempt, rcfg.max_retries, last_error, wait)
  end
  require("tools.subagents.events").retry(ctx, attempt, rcfg.max_retries, last_error, wait)
  if ctx.gateway_headless then require("copas").sleep(wait)
  else os.execute(string.format("sleep %d", wait)) end
  if not ctx.gateway_headless then ui.restart_spinner() end
end

return M
