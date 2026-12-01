-- reader.lua — Materializa o histórico a partir do legado e dos journals.
local json = require("json")
local common = require("session.store.common")
local journal = require("session.store.journal")
local M = {}

local legacy_reader = require("session.store.reader.legacy")
local read_legacy = legacy_reader.read

local function compaction_id(entries)
  for i = #entries, 1, -1 do
    if entries[i].type == "compaction" then return entries[i].id end
  end
end

local function message_ids(entries)
  local ids = {}
  for _, entry in ipairs(entries) do
    if entry.type == "message" and entry.id then ids[entry.id] = true end
  end
  return ids
end

local function apply_event(entries, event)
  if event.type == "session_reset" then
    if compaction_id(entries) ~= event.expected_compaction_id then return entries end
    local active_ids = message_ids(entries)
    for _, id in ipairs(event.covered_ids or {}) do
      if not active_ids[id] then return entries end
    end
    local covered, remaining = {}, {}
    for _, id in ipairs(event.covered_ids or {}) do covered[id] = true end
    for _, entry in ipairs(entries) do
      if entry.type ~= "session" and entry.type ~= "compaction"
          and entry.type ~= "session_tokens"
          and not (entry.type == "message" and covered[entry.id]) then
        remaining[#remaining + 1] = entry
      end
    end
    return remaining
  end
  if event.type == "session" then
    for _, entry in ipairs(entries) do
      if entry.type == "session" then return entries end
    end
    entries[#entries + 1] = event
    return entries
  end
  if event.type ~= "compaction" then
    if event.type == "message" or event.type == "session_tokens" then
      entries[#entries + 1] = event
    end
    return entries
  end

  if compaction_id(entries) ~= event.expected_compaction_id then return entries end
  local active_ids = message_ids(entries)
  for _, id in ipairs(event.covered_ids or {}) do
    if not active_ids[id] then return entries end
  end

  local covered = {}
  for _, id in ipairs(event.covered_ids or {}) do covered[id] = true end
  local retained = {}
  for _, entry in ipairs(entries) do
    if entry.type ~= "compaction"
        and not (entry.type == "message" and covered[entry.id]) then
      retained[#retained + 1] = entry
    end
  end
  retained[#retained + 1] = {
    type = "compaction", id = event.id, summary = event.summary,
    details = event.details, tokens_before = event.tokens_before,
    timestamp = event.timestamp,
  }
  for _, message in ipairs(event.retained_messages or {}) do
    retained[#retained + 1] = message
  end
  return retained
end

function M.read_entries(session_id)
  if not common.is_valid_session_id(session_id) then return {} end
  local legacy_path = common.jsonl_path(session_id)
  if not legacy_path then return {} end
  local legacy_entries, legacy_signature = read_legacy(session_id)
  local snapshot, has_snapshots = journal.read_best_snapshot(
    common.session_snapshot_dir(session_id), legacy_signature)
  local snapshot_invalidated = has_snapshots and not snapshot and legacy_signature ~= "missing"
  local entries = snapshot and snapshot.entries or legacy_entries
  local frontier = snapshot and snapshot.frontier or {}
  local events, current_frontier = journal.read(common.session_journal_dir(session_id))
  for _, event in ipairs(events) do
    if event.sequence > (frontier[event.writer_id] or 0) then
      entries = apply_event(entries, event)
    end
  end
  local events_since_snapshot = 0
  for _, event in ipairs(events) do
    if event.sequence > (frontier[event.writer_id] or 0) then
      events_since_snapshot = events_since_snapshot + 1
    end
  end
  if snapshot_invalidated or events_since_snapshot >= 64 then
    journal.write_snapshot(common.session_snapshot_dir(session_id), {
      entries = entries, legacy_signature = legacy_signature,
    }, current_frontier)
  end
  return entries
end

function M.legacy_signature(session_id)
  local _, value = read_legacy(session_id)
  return value
end

function M.read_active_entries(session_id)
  return M.read_entries(session_id)
end

function M.read_messages(session_id)
  local entries = M.read_entries(session_id)
  local messages = {}
  for _, entry in ipairs(entries) do
    if entry.type == "message" or entry.role then
      messages[#messages + 1] = {
        role = entry.role, content = entry.content, tokens = entry.tokens,
        timestamp = entry.timestamp, tool_calls = entry.tool_calls,
        tool_call_id = entry.tool_call_id, reasoning = entry.reasoning,
        pasted_texts = entry.pasted_texts, id = entry.id,
      }
    end
  end
  return messages
end

return M
