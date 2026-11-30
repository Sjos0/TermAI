-- compact.lua — Reescreve transcript somente se o snapshot ainda for atual.
local json = require("json")
local generate = require("session.generate")
local reader = require("session.store.reader")
local with_exclusive = require("session.store.writer.file_ops.with_exclusive")
local write_atomic = require("session.store.writer.file_ops.write_atomic")

return function(session_id, key, summary, tokens_before, recent_msgs, details,
    snapshot_ids, expected_compaction_id, compaction_id)
  recent_msgs = recent_msgs or {}
  if not require("session.store.index").ensure_dir() then return false end

  return with_exclusive(session_id, function(path)
    -- A verificação ocorre depois de obter o lock exclusivo. Se outro processo
    -- anexou mensagens ou compactou o histórico durante a geração do resumo,
    -- não substituímos o transcript com um snapshot obsoleto.
    local active_entries = reader.read_active_entries(session_id)
    local current_compaction_id
    local current_message_ids = {}
    for i = 1, #active_entries do
      local entry = active_entries[i]
      if entry.type == "compaction" then
        current_compaction_id = entry.id
      elseif entry.type == "message" and (entry.role == "user"
          or entry.role == "assistant"
          or (entry.role == "tool" and entry.tool_call_id
            and entry.tool_call_id ~= "")) then
        current_message_ids[entry.id] = true
      end
    end
    if current_compaction_id ~= expected_compaction_id then
      return false, "store_changed"
    end
    if type(snapshot_ids) == "table" then
      -- O snapshot deve apontar para um transcript existente. Cabeçalhos
      -- antigos podem estar ausentes, mas, quando presentes, devem ser válidos.
      if #active_entries == 0 then return false, "store_changed" end
      if active_entries[1].type == "session" and active_entries[1].id ~= session_id then
        return false, "store_changed"
      end
      -- Rejeita tanto mensagens externas novas quanto mensagens do snapshot
      -- que desapareceram do disco desde que o contexto foi carregado.
      for id in pairs(current_message_ids) do
        if not snapshot_ids[id] then return false, "store_changed" end
      end
      for id in pairs(snapshot_ids) do
        if not current_message_ids[id] then return false, "store_changed" end
      end
    end

    local lines = {}
    lines[#lines + 1] = json.encode({
      type = "session",
      version = 1,
      id = session_id,
      key = key,
      timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    })
    local comp_entry = {
      type = "compaction",
      id = compaction_id or ("comp_" .. os.time()),
      summary = summary or "Contexto anterior compactado.",
      tokens_before = tokens_before or 0,
      timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    }
    if details then comp_entry.details = details end
    lines[#lines + 1] = json.encode(comp_entry)

    for i = 2, #recent_msgs do
      local msg = recent_msgs[i]
      if msg then
        local entry = {
          type = "message",
          id = msg._session_entry_id
            or (msg._session_entry_ids and msg._session_entry_ids[1])
            or generate.entry_id(),
          role = msg.role,
          content = msg.content,
          tokens = msg.tokens or 0,
          timestamp = msg.timestamp or os.date("!%Y-%m-%dT%H:%M:%SZ"),
          tool_calls = msg.tool_calls,
          tool_call_id = msg.tool_call_id,
          reasoning = msg.reasoning,
        }
        if msg.pasted_texts then entry.pasted_texts = msg.pasted_texts end
        lines[#lines + 1] = json.encode(entry)
      end
    end
    return write_atomic(path, table.concat(lines, "\n") .. "\n")
  end)
end
