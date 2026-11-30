-- compact.lua — Compactação append-only validada por IDs e versão-base.
local generate = require("session.generate")
local common = require("session.store.common")
local journal = require("session.store.journal")
local reader = require("session.store.reader")

local function retained_message(msg)
  return {
    type = "message",
    id = msg._session_entry_id or (msg._session_entry_ids and msg._session_entry_ids[1])
      or generate.entry_id(),
    role = msg.role, content = msg.content, tokens = msg.tokens or 0,
    timestamp = msg.timestamp or os.date("!%Y-%m-%dT%H:%M:%S"),
    tool_calls = msg.tool_calls, tool_call_id = msg.tool_call_id,
    reasoning = msg.reasoning, pasted_texts = msg.pasted_texts,
  }
end

local function current_compaction(entries)
  for i = #entries, 1, -1 do
    if entries[i].type == "compaction" then return entries[i].id end
  end
end

return function(session_id, key, summary, tokens_before, recent_msgs, details,
    snapshot_ids, expected_compaction_id, compaction_id)
  if not common.is_valid_session_id(session_id) or not common.jsonl_path(session_id) then
    return false, "session_id inválido ou caminho inseguro"
  end
  local active = reader.read_active_entries(session_id)
  if current_compaction(active) ~= expected_compaction_id then
    return false, "store_changed"
  end

  local active_ids = {}
  for _, entry in ipairs(active) do
    if entry.type == "message" and entry.id then active_ids[entry.id] = true end
  end
  local covered_ids = {}
  for id in pairs(snapshot_ids or {}) do
    if not active_ids[id] then return false, "store_changed" end
    covered_ids[#covered_ids + 1] = id
  end
  table.sort(covered_ids)

  local retained_messages = {}
  for i = 2, #(recent_msgs or {}) do
    if recent_msgs[i] and recent_msgs[i].role then
      retained_messages[#retained_messages + 1] = retained_message(recent_msgs[i])
    end
  end
  local event = {
    type = "compaction", id = compaction_id or generate.entry_id(),
    expected_compaction_id = expected_compaction_id,
    summary = summary or "Contexto anterior compactado.",
    tokens_before = tokens_before or 0, details = details,
    covered_ids = covered_ids, retained_messages = retained_messages,
    timestamp = os.date("!%Y-%m-%dT%H:%M:%S"),
  }
  local saved, err = journal.append(common.session_journal_dir(session_id), event)
  if not saved then return false, err end

  local refreshed = reader.read_active_entries(session_id)
  if current_compaction(refreshed) ~= event.id then return false, "store_changed" end
  local _, frontier = journal.read(common.session_journal_dir(session_id))
  journal.write_snapshot(common.session_snapshot_dir(session_id), {
    entries = refreshed, generation = event.id,
    legacy_signature = reader.legacy_signature(session_id),
  }, frontier)
  return true
end
