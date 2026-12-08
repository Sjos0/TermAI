-- Fachada de request síncrono: mantém retry, rotação e persistência do turno.
local json = require("json")
local utils = require("agent.api.utils")
local payload_mod = require("agent.api.payload")
local error_log = require("agent.api.request_stream.error_log")
local key_rotation = require("agent.api.request_stream.streamer.key_rotation")
local transport = require("agent.api.request_sync.transport")
local response = require("agent.api.request_sync.response")
local M = {}

-- Execute a non-streaming model request with retries and provider key rotation.
function M.pensar_sync(ctx, txt, role)
  local rcfg = utils.get_req_cfg(ctx)
  local payload = payload_mod.build_payload(ctx, txt, role, false)
  if not payload then
    if txt ~= nil then table.remove(ctx.msgs) end
    return "[ERRO_OVERFLOW] Prompt excede a janela de contexto (local)", "", nil
  end
  local models_mod = require("models")
  local key_rounds = math.max(1, tonumber(ctx.active.api_key_count) or 0)
  local last_error
  for key_round = 1, key_rounds do
    for attempt = 1, rcfg.max_retries do
      local body, http_status, transport_error = transport.send(ctx, payload, rcfg, utils)
      local ok, rep
      if transport_error then ok, rep = false, transport_error
      else ok, rep = pcall(json.decode, body) end
      if ok and rep and rep.choices and rep.choices[1] then
        key_rotation.record(models_mod, ctx.active, true)
        if rep.usage then ctx.usage_acc = require("agent.api.usage").add(ctx.usage_acc, rep.usage) end
        local fresh = false
        if rep.usage and rep.usage.total_tokens then
          local current, previous = rep.usage.total_tokens, ctx.tokens or 0
          if previous == 0 or current >= previous * 0.5 then
            ctx.tokens, fresh = current, true
          elseif not ctx.gateway_headless then
            io.write(string.format(
              "\\27[38;5;240m[token-debug] Queda suspeita (sync): provider=%d prev=%d est=%d — mantendo anterior\\27[0m\\n",
              current, previous, utils.estimate_tokens(ctx.msgs)))
          end
        end
        utils.ensure_tokens(ctx)
        ctx.tokens_fresh = fresh
        local msg = rep.choices[1].message or {}
        local content = utils.strip_thinking_tags(msg.content or "")
        local tool_calls
        if msg.tool_calls and #msg.tool_calls > 0 then
          tool_calls = {}
          for _, call in ipairs(msg.tool_calls) do
            local fn = call["function"] or {}
            local ok_args, args = pcall(json.decode,
              (fn.arguments and fn.arguments ~= "") and fn.arguments or "{}")
            tool_calls[#tool_calls + 1] = {
              id = call.id or "", name = fn.name or "",
              args = (ok_args and type(args) == "table") and args or {},
            }
          end
        end
        local assistant = { role = "assistant", content = content }
        if msg.tool_calls then assistant.tool_calls = msg.tool_calls end
        table.insert(ctx.msgs, assistant)
        return content, "", tool_calls
      end
      local decode_error = transport_error or (not ok and tostring(rep) or nil)
      last_error = utils.redact_secret(response.error(rep, decode_error), ctx.active.api_key)
      local retryable, parsed_status = error_log.should_retry(last_error, body, http_status)
      http_status = http_status or parsed_status
      if http_status then last_error = last_error .. " (HTTP " .. tostring(http_status) .. ")" end
      error_log.record(attempt, rcfg.max_retries,
        key_rotation.endpoint_label(ctx.active, utils), last_error,
        utils.redact_secret(body, ctx.active.api_key))
      if not retryable then break end
      if attempt < rcfg.max_retries then
        local wait = utils.wait_time(attempt, rcfg)
        if ctx.gateway_headless then require("copas").sleep(wait)
        else os.execute(string.format("sleep %d", wait)) end
      end
    end
    key_rotation.record(models_mod, ctx.active, false)
    if key_round < key_rounds and not key_rotation.rotate(models_mod, ctx) then break end
  end
  return "[ERRO DE COMUNICACAO] " .. tostring(last_error or "Sem resposta do servidor"), "", nil
end

return M
