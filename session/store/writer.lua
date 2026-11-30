-- session/store/writer.lua — Fachada do subsistema de gravação JSONL.
local common = require("session.store.common")
local append_cache = require("session.store.writer.append_cache")
local file_ops = require("session.store.writer.file_ops")
local M = {}

local function get_index_mod()
  return require("session.store.index")
end

function M.append_entry(session_id, entry)
  return append_cache.append(session_id, entry)
end

function M.write_header(session_id, key)
  return file_ops.write_header(session_id, key)
end

function M.append_message(session_id, msg)
  if not msg.type then msg.type = "message" end
  return M.append_entry(session_id, msg)
end

function M.delete_file(session_id)
  return file_ops.delete_file(session_id)
end

function M.list_transcript_files()
  get_index_mod().ensure_dir()
  local files = {}
  local handle = io.popen('ls "' .. common.SESSIONS_DIR .. '" 2>/dev/null')
  if handle then
    for entry in handle:lines() do
      if entry:match("%.jsonl$") and not entry:match("checkpoint") then
        files[#files + 1] = entry:match("^(.+)%.jsonl$")
      end
    end
    handle:close()
  end
  return files
end

function M.rewrite_compacted_session(session_id, key, summary, tokens_before, recent_msgs,
    details, snapshot_ids, expected_compaction_id, compaction_id)
  return file_ops.rewrite_compacted_session(
    session_id, key, summary, tokens_before, recent_msgs, details,
    snapshot_ids, expected_compaction_id, compaction_id)
end

return M
