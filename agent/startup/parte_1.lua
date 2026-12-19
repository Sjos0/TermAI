-- agent/startup/parte_1.lua — exporta: run, load_context.
local resultado = require("lib.result")

return function(M, N)
  local ui, session, api, core, c, rr, classif, tcm, REPLAY_N = N.ui, N.session, N.api, N.core, N.c, N.rr, N.classif, N.tcm, N.REPLAY_N

  function M.load_context(ctx, history, rebuild_system)
    return N.history_loader.load(ctx, history, rebuild_system)
  end

  function M.run(ctx, reset_info)
    io.write(c.cls .. "\27[3J")
    ui.header(ctx.active.name or ctx.active.ref, session.current())
    if reset_info then
      local reason = reset_info.reason == "daily" and "diário" or "por inatividade"
      io.write("\27[38;5;245m[RESET] Reset automático (" .. reason .. "): "
        .. reset_info.from .. " → " .. reset_info.to .. "\27[0m\n\n")
      io.flush()
    end
    local _history = M.load_context(ctx)
    if #_history == 0 then return end
    local total     = #_history
    local start_idx = math.max(1, total - REPLAY_N + 1)
    local tw        = core.tw()
    local tag       = " ⬡ " .. session.current() .. " "
    local dashes    = math.max(0, tw - #tag - 1)
    io.write("\27[38;5;238m"
      .. string.rep("─", math.floor(dashes / 2)) .. tag
      .. string.rep("─", dashes - math.floor(dashes / 2))
      .. "\27[0m\n\n")
    if start_idx > 1 then
      io.write("\27[38;5;245m ··· " .. (start_idx - 1)
        .. " mensagens anteriores não exibidas\27[0m\n\n")
    end
    local last_tool_cmd  = nil
    local tc_id_map      = {}  -- tool_call_id → display string (tool individual)
    local tc_group_map   = {}  -- tool_call_id → {gid, size, name} (corrida de Read)
    local pending_groups = {}  -- gid → {names={}, oks={}, size=N}
    local function flush_group(gid)
      local g = pending_groups[gid]
      if g and #g.names > 0 then
        ui.tool_group_read_replay(g.names, g.oks)
        pending_groups[gid] = nil
      end
    end
    for i = start_idx, total do
      local msg = _history[i]
      if msg._compaction then
        last_tool_cmd, tc_id_map, tc_group_map, pending_groups = nil, {}, {}, {}
        local preview = msg.content or ""
        if #preview > 300 then preview = preview:sub(1, 297) .. "..." end
        io.write("\27[38;5;245m[COMPACT] " .. preview .. "\27[0m\n\n")
      elseif msg.role == "assistant" and msg.tool_calls then
        -- v2.4/2.5: NÃO chama tool_start aqui — replay não anima "em progresso",
        -- só mapeia (individual ou agrupado) pro que vem depois usar.
        if msg._reasoning then rr.show_reasoning(msg._reasoning) end
        if msg.content and msg.content ~= "" then ui.ai_msg(msg.content) end
        last_tool_cmd = tcm.map_tool_calls(msg.tool_calls, tc_id_map, tc_group_map) or last_tool_cmd
      elseif msg.role == "tool" then
        -- v2.5: resolve por grupo primeiro; senão, individual (como já era).
        local ginfo = msg.tool_call_id and tc_group_map[msg.tool_call_id]
        if ginfo then
          local g = pending_groups[ginfo.gid]
          if not g then
            g = { names = {}, oks = {}, size = ginfo.size }
            pending_groups[ginfo.gid] = g
          end
          g.names[#g.names + 1] = ginfo.name
          g.oks[#g.oks + 1]     = resultado.sucesso(msg.content or "")
          if #g.names >= g.size then flush_group(ginfo.gid) end
        else
          local cmd = (msg.tool_call_id and tc_id_map[msg.tool_call_id])
                   or last_tool_cmd or "Exec"
          ui.tool_replay(cmd, msg.content or "", resultado.sucesso(msg.content or ""))
          if not msg.tool_call_id then last_tool_cmd = nil end
        end
      else
        local kind, a, b, d = classif.classify(msg.role, msg.content)
        if kind == "skip" then
          -- v6: válvula de segurança — se a mensagem foi pulada por falta de conteúdo textual,
          -- mas continha raciocínio (reasoning), ainda exibe o box de pensamento.
          if msg._reasoning then
            last_tool_cmd, tc_id_map, tc_group_map, pending_groups = nil, {}, {}, {}
            rr.show_reasoning(msg._reasoning)
          end
        elseif kind == "user" then
          last_tool_cmd, tc_id_map, tc_group_map, pending_groups = nil, {}, {}, {}
          ui.user_msg(a, msg.pasted_texts)
        elseif kind == "assistant" then
          last_tool_cmd, tc_id_map, tc_group_map, pending_groups = nil, {}, {}, {}
          if msg._reasoning then rr.show_reasoning(msg._reasoning) end
          ui.ai_msg(a)
        elseif kind == "tool_call" then
          last_tool_cmd = a
        elseif kind == "tool_call_with_text" then
          last_tool_cmd = nil
          if msg._reasoning then rr.show_reasoning(msg._reasoning) end
          ui.ai_msg(b); last_tool_cmd = a
        elseif kind == "tool_result" then
          ui.tool_replay(last_tool_cmd or a, d, (b == "ok")); last_tool_cmd = nil
        end
      end
    end
    -- v2.5: flush de grupos que a janela do REPLAY_N cortou no meio — mostra
    -- o que tem em vez de descartar silenciosamente.
    for gid in pairs(pending_groups) do flush_group(gid) end
    io.write("\27[38;5;238m" .. string.rep("─", tw) .. "\27[0m\n\n")
    io.flush()
    local s = session.status and session.status() or nil
    local last_time = s and s.last_activity and s.last_activity ~= ""
      and s.last_activity:match("T(%d%d:%d%d)") or nil
    ui.footer(ctx.tokens, ctx.active.context_window, nil, last_time)
  end
end
