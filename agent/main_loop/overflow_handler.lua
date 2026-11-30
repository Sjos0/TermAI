-- overflow_handler.lua — Recuperação de overflow sem perder o cursor de flush.
local banners = require("agent.banners")
local ag_loop = require("agent.loop")
local compact_mod = require("agent.compaction")
local timestamp = require("agent.main_loop.timestamp")
local flush_cursor = require("agent.main_loop.flush_cursor")
local M = {}

local function handle(ctx, stamped_input, msgs_before, flush_msgs_start)
  io.write("\27[38;5;220m[WARN] Contexto excedido! Compactando com LLM e tentando novamente...\27[0m\n\n")
  io.flush()

  local mf_cfg = compact_mod.get_mf_config(ctx)
  banners.compactacao(ctx.tokens, mf_cfg)
  local cursor_anchor = flush_cursor.capture(ctx, flush_msgs_start)
  local compact_ok, motivo = compact_mod.do_compaction_guarded(ctx)
  local new_start = flush_msgs_start

  if compact_ok then
    new_start = #ctx.msgs + 1
    local session = require("session")
    if session.save_flush_index then session.save_flush_index(#ctx.msgs, ctx.msgs) end
  elseif motivo == "store_busy" then
    io.write("\27[38;5;220m   [WARN] Outra instância está usando este histórico. A compactação foi cancelada sem alterar o histórico.\27[0m\n")
  elseif motivo == "store_changed" then
    io.write("\27[38;5;220m   [WARN] O histórico foi atualizado por outra instância; o cursor de flush foi refeito pela identidade da mensagem anterior.\27[0m\n")
    new_start = flush_cursor.rebase(ctx, cursor_anchor)
  elseif motivo == "api_error" or motivo == "thrashing" then
    io.write("\27[38;5;203m   [FAIL] Compactação de emergência falhou. O histórico foi preservado.\27[0m\n")
    io.write("\27[38;5;245m   Tente usar /reset para limpar o contexto ou aguarde a recuperação da API.\27[0m\n\n")
  end
  io.flush()

  local new_msgs_before = #ctx.msgs
  local resp, elapsed, _, is_overflow, stream_complete, reasoning =
    ag_loop.rodar(ctx, stamped_input, "user")
  local end_time = timestamp.to_hhmm(timestamp.capture())
  return {
    msgs_before = new_msgs_before, flush_msgs_start = new_start,
    resp = resp, elapsed = elapsed, is_overflow = is_overflow,
    stream_complete = stream_complete, reasoning = reasoning, end_time = end_time,
  }
end

M.handle = handle
return M
