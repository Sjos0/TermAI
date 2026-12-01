-- save_message.lua — Persiste uma mensagem e atualiza os contadores da sessão.
local state = require("session.manager.state")
local date_utils = require("session.manager.date_utils")
local session_ops = require("session.manager.session_ops")
local generate = require("session.generate")
local store = require("session.store")

return function(role, content, tokens, skip_counters, reasoning, tool_calls,
    tool_call_id, pasted_texts, incomplete, message_ref)
  local entry = {
    id = generate.entry_id(),
    role = role,
    content = content,
    tokens = tokens or 0,
    timestamp = date_utils.now_iso(),
  }
  if incomplete then entry.incomplete = true end
  if pasted_texts and type(pasted_texts) == "table" then
    entry.pasted_texts = pasted_texts
  end
  if role == "assistant" and reasoning and reasoning ~= "" then
    entry.reasoning = reasoning
  end
  if role == "assistant" and tool_calls and type(tool_calls) == "table" and #tool_calls > 0 then
    entry.tool_calls = tool_calls
  end
  if role == "tool" and tool_call_id and tool_call_id ~= "" then
    entry.tool_call_id = tool_call_id
  end
  local saved = store.append_message(state._current, entry)
  if not saved then return false end
  if message_ref then message_ref._session_entry_id = entry.id end
  if not skip_counters then
    local now = date_utils.now_iso()
    local updated, current = store.update_session(state._current, function(session)
      session.msg_count = (session.msg_count or 0) + 1
      if tokens and tokens > 0 then session.total_tokens = tokens end
      session.updated_at = now
      session.last_activity = now
    end)
    if not updated then
      io.write("\27[38;5;220m[WARN] Mensagem persistida no journal, mas os metadados da sessão não foram atualizados.\27[0m\n")
      io.flush()
      return true, entry.id
    end
    local local_session = session_ops.find_session(state._current)
    if local_session and current then
      for key, value in pairs(current) do local_session[key] = value end
    end
  end
  return true, entry.id
end
