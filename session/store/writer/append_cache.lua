-- append_cache.lua — Cada processo grava somente no próprio shard imutável.
local common = require("session.store.common")
local journal = require("session.store.journal")
local M = {}
local validated_sessions = {}

function M.close()
  journal.close_all()
  validated_sessions = {}
  return true
end

function M.append(session_id, entry)
  if not common.is_valid_session_id(session_id) then return false end
  -- Validate the legacy path once per process/session. New writes target a
  -- separate append-only shard and never follow the legacy transcript path.
  if not validated_sessions[session_id] then
    if not common.jsonl_path(session_id) then return false end
    validated_sessions[session_id] = true
  end
  local directory = common.session_journal_dir(session_id)
  if not directory then return false end
  local ok, _, sequence = journal.append(directory, entry)
  if ok and sequence % 64 == 0 then
    require("session.store.reader").read_entries(session_id)
  end
  return ok == true
end

return M
