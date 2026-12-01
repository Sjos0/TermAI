-- compaction_handler.lua — Compactação automática e rebase do cursor de flush.
local mf = require("memoryflush")
local banners = require("agent.banners")
local compact_mod = require("agent.compaction")
local flush_cursor = require("agent.main_loop.flush_cursor")
local M = {}

local function handle(ctx, flush_msgs_start)
  local mf_cfg = compact_mod.get_mf_config(ctx)
  if not mf.deve_compactar(ctx.tokens, mf_cfg) then
    return {flush_msgs_start = flush_msgs_start}
  end

  banners.compactacao(ctx.tokens, mf_cfg)
  local cursor_anchor = flush_cursor.capture(ctx, flush_msgs_start)
  local sucesso, resultado = compact_mod.do_compaction_guarded(ctx)
  if sucesso then
    if resultado == "poda_mecanica" then
      io.write("\n\27[38;5;114m[OK] Poda mecânica liberou espaço — compactação via LLM não foi necessária.\27[0m\n\n")
    else
      io.write("\n\27[38;5;114m[OK] Compactação concluída. Histórico de tokens otimizado para a sessão!\27[0m\n\n")
    end
    io.flush()
    local session = require("session")
    if session.save_flush_index then session.save_flush_index(#ctx.msgs, ctx.msgs) end
    return {flush_msgs_start = #ctx.msgs + 1}
  end

  if resultado == "api_error" then
    io.write("\n\27[38;5;220m[WARN] A compactação foi abortada por falha na API. O histórico foi protegido e mantido intacto.\27[0m\n\n")
  elseif resultado == "empty_summary" then
    io.write("\n\27[38;5;220m[WARN] A compactação foi abortada: resumo vazio retornado pelo modelo. O histórico foi protegido e mantido intacto.\27[0m\n\n")
  elseif resultado == "store_busy" then
    io.write("\n\27[38;5;220m[WARN] Outra instância está usando este histórico. A compactação foi cancelada sem alterar o histórico.\27[0m\n\n")
  elseif resultado == "store_changed" then
    io.write("\n\27[38;5;220m[WARN] O histórico mudou durante a compactação. O contexto foi recarregado; o cursor será refeito pela identidade da última mensagem já processada.\27[0m\n\n")
  elseif resultado == "thrashing" then
    io.write("\n\27[38;5;203m[FAIL] Compactação pausada após tentativas repetidas. Histórico intacto; revise manualmente o limite de contexto.\27[0m\n\n")
  end
  io.flush()

  local next_start = flush_msgs_start
  if resultado == "store_changed" then
    next_start = flush_cursor.rebase(ctx, cursor_anchor)
  end
  return {flush_msgs_start = next_start}
end

M.handle = handle
return M
