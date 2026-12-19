-- turn_executor.lua — Execução compartilhada de uma mensagem em qualquer canal.
local runtime = require("agent.runtime")
local ui = require("ui")
local api = require("agent.api")
local loop = require("agent.loop")
local harness = require("agent.harness")
local timestamp = require("agent.main_loop.timestamp")
local persistence = require("agent.main_loop.persistence")
local overflow = require("agent.main_loop.overflow_handler")
local M = {}

local function warn_incomplete()
  io.write("\n\27[38;5;220m[WARN] Resposta incompleta — o stream foi cortado"
    .. " (timeout de " .. api.CURL_TIMEOUT .. "s).\27[0m\n")
  io.write("\27[38;5;245m   A resposta acima pode estar truncada."
    .. " Se necessário, peça para continuar.\27[0m\n\n")
  io.flush()
end

local function capture_sink()
  local full, reasoning = "", ""
  return {
    start = function() full, reasoning = "", "" end,
    confirm = function() end,
    reasoning = function(token) reasoning = reasoning .. token end,
    token = function(token) full = full .. token end,
    finish = function() return full, reasoning end,
  }
end

local function execute(ctx, input, flush_msgs_start, opts)
  opts = opts or {}
  local previous_headless, stream, previous_sink = ctx.gateway_headless, nil, nil
  if opts.headless then
    local ok, loaded = pcall(require, "ui.stream")
    if not ok then return nil, { code = "stream_unavailable" } end
    stream, previous_sink = loaded, loaded.get_sink()
    ctx.gateway_headless = true
    stream.set_sink(opts.sink or capture_sink())
  end
  local function run_body()
    local pasted = opts.pasted_texts or {}
    if not opts.silent and not opts.headless then ui.user_msg(opts.display_input or input, pasted) end

    local started = timestamp.capture()
    local stamped = "[" .. started .. "] " .. input
    local msgs_before = #ctx.msgs
    local response, elapsed, _, is_overflow, complete, reasoning =
      loop.rodar(ctx, stamped, "user")
    local end_time = timestamp.to_hhmm(timestamp.capture())
    pcall(harness.depois_do_turno, { completo = complete ~= false })

    if complete == false and not is_overflow and not ctx.cancel_requested and not opts.silent then
      warn_incomplete()
    end

    if is_overflow and not ctx.cancel_requested then
      local result = overflow.handle(ctx, stamped, msgs_before, flush_msgs_start)
      msgs_before, flush_msgs_start = result.msgs_before, result.flush_msgs_start
      response, elapsed = result.resp, result.elapsed
      is_overflow, complete = result.is_overflow, result.stream_complete
      reasoning, end_time = result.reasoning, result.end_time
    end

    local original = opts.original_input or input
    local save_input = "[" .. started .. "] " .. original
    local before = persistence.adjust_before(ctx, msgs_before, stamped)
    local persisted = persistence.save_exchange(
      ctx, before, reasoning, save_input, ctx.tokens_fresh, pasted, complete)
    if not opts.silent and not opts.headless then
      ui.footer(ctx.tokens, ctx.active.context_window, elapsed, end_time)
    end

    local failed = not persisted or type(response) ~= "string" or response == ""
      or response:match("^%[ERRO") ~= nil
    local status = ctx.cancel_requested and "cancelled" or (failed and "failed" or "completed")
    return {
      status = status,
      errorCode = not persisted and "persistence_failed" or (status == "failed" and "agent_error" or nil),
      response = response, elapsed = elapsed, overflow = is_overflow,
      streamComplete = complete, persisted = persisted, endTime = end_time,
      flushMsgsStart = flush_msgs_start, tokens = ctx.tokens,
    }
  end
  local result, run_error
  if opts.runtime_run then
    result, run_error = runtime.execute(opts.runtime_run, run_body)
  else
    result, run_error = runtime.with_turn(ctx, { source = opts.source or "tui" }, run_body)
  end
  if stream then
    pcall(stream.set_sink, previous_sink)
    ctx.gateway_headless = previous_headless
  end
  return result, run_error
end

M.run = execute
return M
