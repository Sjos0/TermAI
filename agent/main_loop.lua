-- main_loop.lua — Orquestrador do ciclo principal do agente (fachada).
-- A execução/persistência de mensagens é compartilhada com os canais remotos.
local input_mod = require("ui.input")
local restart_mod = require("agent.restart")
local subagents = require("tools.subagents")
local sub_block = require("ui.subagent_block")

local compaction_h = require("agent.main_loop.compaction_handler")
local flush_h = require("agent.main_loop.flush_handler")
local commands_r = require("agent.main_loop.commands_router")
local flush_init = require("agent.main_loop.flush_init")
local idle_poll = require("agent.main_loop.idle_poll")
local turn_executor = require("agent.main_loop.turn_executor")

local PROMPT_TEXT = "\27[1m\27[38;5;39m❯\27[0m "
local function is_tty()
  return os.execute("test -t 0") == true
end

local M = {}

function M.run(ctx)
  local flush_msgs_start = flush_init.compute(ctx)
  ctx.flush_msgs_start = flush_msgs_start

  while true do
    flush_msgs_start = ctx.flush_msgs_start or flush_msgs_start
    local comp = compaction_h.handle(ctx, flush_msgs_start)
    flush_msgs_start = comp.flush_msgs_start
    ctx.flush_msgs_start = flush_msgs_start

    if restart_mod.check() then goto continue end

    local on_idle = idle_poll.make_on_idle(ctx, PROMPT_TEXT)
    sub_block.flush(ctx.agent_id, true, nil)
    local input, pasted_texts, raw_input, wake =
      input_mod.read(is_tty() and { on_idle = on_idle } or nil)
    if wake then
      input, raw_input, pasted_texts = "",
        "[sistema] Os subagentes terminaram. Leia as mensagens do sistema e continue.", {}
    end
    if not input then
      local active = subagents.active_count(ctx)
      if active > 0 then
        require("tools.subagents.control").matar_todos(ctx)
        print(string.format(
          "\n%d subagente(s) encerrado(s) ao sair; o trabalho parcial fica salvo.", active))
      end
      print("\nSaindo...")
      break
    end
    if input == "" and not wake then goto continue end

    flush_msgs_start = ctx.flush_msgs_start or flush_msgs_start
    local fl = flush_h.handle(ctx, raw_input, flush_msgs_start)
    flush_msgs_start = fl.flush_msgs_start
    ctx.flush_msgs_start = flush_msgs_start

    local cmd = commands_r.route(input, ctx, flush_msgs_start)
    local display_input = cmd.input or input
    flush_msgs_start = cmd.flush_msgs_start or flush_msgs_start
    ctx.flush_msgs_start = flush_msgs_start
    if cmd.action == "continue" then goto continue end
    if cmd.action == "break" then break end

    local result, err = turn_executor.run(ctx, raw_input, flush_msgs_start, {
      source = "tui", display_input = display_input,
      original_input = input, pasted_texts = pasted_texts,
    })
    if not result then
      io.stderr:write("[WARN] Turno não iniciado: " .. tostring(err and err.code or err) .. "\n")
    else
      flush_msgs_start = result.flushMsgsStart or flush_msgs_start
      ctx.flush_msgs_start = flush_msgs_start
    end

    restart_mod.check()
    ::continue::
  end
end

return M
