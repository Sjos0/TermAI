-- save_compaction.lua — Persiste uma compactação antes de confirmar o novo contexto.
local state = require("session.manager.state")
local date_utils = require("session.manager.date_utils")
local session_ops = require("session.manager.session_ops")
local generate = require("session.generate")
local store = require("session.store")

return function(summary, tokens_before, recent_msgs, details)
  local session = session_ops.find_session(state._current)
  local key = session and session.key or "default"
  if recent_msgs and #recent_msgs > 0 then
    if not store.rewrite_compacted_session(
      state._current, key, summary, tokens_before, recent_msgs, details) then
      return false
    end
  else
    local entry = {
      type = "compaction",
      id = generate.entry_id(),
      summary = summary or "Contexto anterior compactado.",
      tokens_before = tokens_before or 0,
      timestamp = date_utils.now_iso(),
    }
    if details then entry.details = details end
    if not store.append_entry(state._current, entry) then return false end
  end
  if session then
    session.compaction_count = (session.compaction_count or 0) + 1
    session.updated_at = date_utils.now_iso()
    session.last_activity = date_utils.now_iso()
  end
  store.save_index(state._index)
  return true
end
