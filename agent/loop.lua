-- agent/loop.lua — Fachada do Loop ReAct do agente.
-- Refatorado a partir do monólito de 187 linhas (Issue #29).
-- v3.0: Interrupção atômica de turnos por cancelamento e injeção invisível
-- de System Messages de login, restart e cancelamento.
--
-- Apenas orquestra o ciclo while e delega protocolo aos submódulos.
-- Contrato público: M.rodar(ctx, input, role, max_iter)
local ui               = require("ui")
local api              = require("agent.api")
local system_messages  = require("agent.loop.system_messages")
local json_path        = require("agent.loop.json_path")
local xml_path         = require("agent.loop.xml_path")

local M = {}

local function rodar_turno(ctx, input, role, max_iter)
  require("tools.subagents").bind(ctx)
  local quiet = ctx.is_subagent == true or ctx.gateway_headless == true
  -- Headless: sem spinner, avisos interativos ou renderização de TUI.
  local cur_text   = input
  local cur_role   = role or "user"
  local iter       = 0
  local elapsed    = 0  -- Acumulado ao longo de TODAS as iterações do turno
                        -- (thinking + tool calls + resposta final), não só a última.
  local raw_limit  = max_iter or ctx.MAX_ITER
  local limit      = (raw_limit == 0) and math.huge or raw_limit
  local stream_complete   = true
  local last_reasoning    = ""
  local vazio_count       = 0
  local MAX_VAZIO_RETRIES = (ctx.cfg
    and ctx.cfg.agents
    and ctx.cfg.agents.defaults
    and ctx.cfg.agents.defaults.hooks
    and ctx.cfg.agents.defaults.hooks.max_vazio_retries) or 2
  local spinner_started = false

  -- Injeções de system messages + memória (só no turno user)
  cur_text, spinner_started = system_messages.prepare_user_turn(ctx, cur_text, cur_role)

  while iter < limit do
    if ctx.cancel_requested then return "[CANCELLED]", elapsed, false, false, false, last_reasoning end
    require("tools.subagents").on_boundary(ctx)
    if not spinner_started and not quiet and not ui.is_running() then ui.start_thinking() end
    spinner_started = false
    local em_regiao = (not quiet) and require("ui.spinner.rotulo").regiao_ativa()
    if em_regiao then ui.begin_request_region() end
    local resp, is_overflow, done_flag, reasoning, tool_calls =
      api.pensar_stream(ctx, cur_text, cur_role)
    if em_regiao then ui.end_request_region() end
    local regiao = require("ui.spinner.rotulo").regiao_ativa()
    elapsed = elapsed + ((quiet or regiao) and 0 or ui.stop_thinking())
    if done_flag ~= nil then stream_complete = done_flag end
    if ctx.cancel_requested then return tostring(resp or ""), elapsed, false, false, false, last_reasoning end
    do -- diagnóstico: uma linha por resposta do modelo (tool calls, tamanho, origem)
      local n = tool_calls and #tool_calls or 0
      local first = n > 0 and tool_calls[1] or nil
      local nm = first and (first.name or (first["function"] and first["function"].name)) or nil
      require("diag.log").info("model_turn", { iter = iter, tool_calls = n, tool_name = nm,
        resp_chars = #tostring(resp or ""), stream_complete = stream_complete == true,
        is_subagent = quiet, run_id = ctx.run_id })
    end
    if is_overflow then
      return resp, elapsed, false, true, stream_complete, ""
    end

    -- ── v2: Caminho nativo JSON ─────────────────────────────────────────
    if tool_calls and #tool_calls > 0 then
      local result = json_path.handle(
        ctx, resp, tool_calls, stream_complete, elapsed, last_reasoning
      )
      if ctx.cancel_requested then
        return tostring(resp or ""), elapsed, false, false, false, last_reasoning
      end
      if result.action == "return" then
        return result.resp, result.elapsed, result.flush_done,
               result.is_overflow, result.stream_complete, result.last_reasoning
      end
      -- continue
      iter = iter + (result.iter_delta or 0)
      cur_text = result.cur_text
      cur_role = result.cur_role
      last_reasoning = result.last_reasoning or ""

    -- ── Caminho legado XML (fallback) ───────────────────────────────────
    else
      local result = xml_path.handle(
        ctx, resp, reasoning, stream_complete, elapsed,
        vazio_count, MAX_VAZIO_RETRIES
      )
      if ctx.cancel_requested then
        return tostring(resp or ""), elapsed, false, false, false, last_reasoning
      end
      if result.action == "return" then
        return result.resp, result.elapsed, result.flush_done,
               result.is_overflow, result.stream_complete, result.last_reasoning
      elseif result.action == "retry" then
        vazio_count = result.vazio_count
        cur_text = result.cur_text
        cur_role = result.cur_role
      else
        -- continue (tools XML executadas)
        iter = iter + (result.iter_delta or 0)
        cur_text = result.cur_text
        cur_role = result.cur_role
        last_reasoning = result.last_reasoning or ""
      end
    end
  end

  if not quiet then ui.agent_limit(limit) end
  return "", elapsed, false, false, stream_complete, ""
end

-- Fim do turno do agente: volta o rótulo ao ocioso e desfaz a região de rolagem.
function M.rodar(ctx, input, role, max_iter)
  local ok, r = pcall(function()
    return table.pack(rodar_turno(ctx, input, role, max_iter))
  end)
  if not (ctx and (ctx.is_subagent == true or ctx.gateway_headless == true)) then
    local rot = require("ui.spinner.rotulo")
    -- Sem região: stop_thinking já rodou por request; ainda assim garante kill final.
    -- Com região: acumula o tempo total do turno aqui.
    if rot.regiao_ativa() then
      if ok then r[2] = ui.stop_thinking() end
    else
      pcall(ui.kill_spinner)
    end
    rot.evento("turn_end")
  end
  if not ok then
    local msg = tostring(r):gsub("\n", " ")
    if ctx and ctx.gateway_headless then
      local ok, logger = pcall(require, "diag.log")
      if ok and type(logger.error) == "function" then
        pcall(logger.error, "gateway_turn_error", { run_id = ctx.run_id })
      end
    elseif ui.show_api_error then
      ui.show_api_error("Erro no turno: " .. msg)
    else
      local core = require("ui.core")
      io.write(core.c.red .. "[ERRO] Erro no turno: " .. msg .. core.c.reset .. "\n")
      io.flush()
    end
    return "", 0, false, false, false, ""
  end
  return table.unpack(r, 1, r.n)
end

return M
