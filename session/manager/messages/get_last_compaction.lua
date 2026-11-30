-- get_last_compaction.lua — Retorna o resumo e detalhes da última compactação.
local state = require("session.manager.state")
local store = require("session.store")

return function(session_id)
  local entries = store.read_active_entries(session_id or state._current)
  for i = #entries, 1, -1 do
    if entries[i].type == "compaction" then
      return entries[i].summary, entries[i].details
    end
  end
  return nil, nil
end
