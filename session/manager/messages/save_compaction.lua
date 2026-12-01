-- save_compaction.lua — Persiste uma compactação antes de confirmar o novo contexto.
local state = require("session.manager.state")
local date_utils = require("session.manager.date_utils")
local session_ops = require("session.manager.session_ops")
local generate = require("session.generate")
local store = require("session.store")

return function(summary, tokens_before, recent_msgs, details, snapshot_msgs)
  local session = session_ops.find_session(state._current)
  local key = session and session.key or "default"
  local snapshot_ids
  if type(snapshot_msgs) == "table" then
    snapshot_ids = {}
    for _, msg in ipairs(snapshot_msgs) do
      if msg._session_entry_id then snapshot_ids[msg._session_entry_id] = true end
    end
  end

  local compaction_id = generate.entry_id()
  local saved, save_error = store.rewrite_compacted_session(
    state._current, key, summary, tokens_before, recent_msgs or {}, details,
    snapshot_ids, state._compaction_id, compaction_id)
  if not saved then return false, save_error end
  state._compaction_id = compaction_id

  local now = date_utils.now_iso()
  local updated, current = store.update_session(state._current, function(entry)
    entry.compaction_count = (entry.compaction_count or 0) + 1
    entry.updated_at = now
    entry.last_activity = now
  end)
  if session then
    if updated and current then
      for field, value in pairs(current) do session[field] = value end
    else
      session.compaction_count = (session.compaction_count or 0) + 1
      session.updated_at = now
      session.last_activity = now
      io.write("\27[38;5;220m[WARN] Compactação salva, mas a atualização dos metadados do índice falhou.\27[0m\n")
      io.flush()
    end
  end
  return true
end
