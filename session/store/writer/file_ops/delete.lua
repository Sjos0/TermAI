-- delete.lua — Reset lógico append-only, limitado ao snapshot observado.
local common = require("session.store.common")
local journal = require("session.store.journal")
local reader = require("session.store.reader")

local function compaction_id(entries)
  for i = #entries, 1, -1 do
    if entries[i].type == "compaction" then return entries[i].id end
  end
end

return function(session_id)
  if not common.is_valid_session_id(session_id) or not common.jsonl_path(session_id) then return false end
  local entries = reader.read_entries(session_id)
  local covered_ids = {}
  for _, entry in ipairs(entries) do
    if entry.type == "message" and entry.id then covered_ids[#covered_ids + 1] = entry.id end
  end
  table.sort(covered_ids)
  local saved, err = journal.append(common.session_journal_dir(session_id), {
    type = "session_reset", expected_compaction_id = compaction_id(entries),
    covered_ids = covered_ids, timestamp = os.date("!%Y-%m-%dT%H:%M:%S"),
  })
  if not saved then return false, err end
  local refreshed = reader.read_entries(session_id)
  local remaining = {}
  for _, entry in ipairs(refreshed) do
    if entry.type == "message" and entry.id then remaining[entry.id] = true end
  end
  for _, id in ipairs(covered_ids) do
    if remaining[id] then return false, "store_changed" end
  end
  local _, frontier = journal.read(common.session_journal_dir(session_id))
  journal.write_snapshot(common.session_snapshot_dir(session_id), {
    entries = refreshed, legacy_signature = reader.legacy_signature(session_id),
  }, frontier)
  return true
end
