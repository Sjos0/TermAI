-- header.lua — Registra o cabeçalho como evento imutável.
local common = require("session.store.common")
local reader = require("session.store.reader")
local journal = require("session.store.journal")

return function(session_id, key)
  if not common.is_valid_session_id(session_id) or not common.jsonl_path(session_id) then return false end
  for _, entry in ipairs(reader.read_entries(session_id)) do
    if entry.type == "session" then return false end
  end
  local event = {
    type = "session", version = 2, id = session_id, key = key,
    timestamp = os.date("!%Y-%m-%dT%H:%M:%S"),
  }
  return journal.append(common.session_journal_dir(session_id), event)
end
