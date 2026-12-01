-- session/store/writer.lua — Fachada do subsistema de gravação append-only.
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
  local ready, directory_error = get_index_mod().ensure_dir()
  if not ready then
    return nil, directory_error or "diretório de sessões indisponível"
  end
  local files, seen, journal_ids = {}, {}, {}
  local journal_root = common.join(common.SESSIONS_DIR, ".journal")
  for _, entry in ipairs(common.list_directories(journal_root)) do
    local encoded = entry:match("^session%-(.+)$")
    local id = encoded and common.decode_session_id(encoded) or nil
    if id and not common.path_has_symlink(common.join(journal_root, entry)) then
      journal_ids[id:gsub(":", "-")] = id
      if not seen[id] then files[#files + 1] = id; seen[id] = true end
    end
  end
  for _, entry in ipairs(common.list_files(common.SESSIONS_DIR)) do
    if entry:match("%.jsonl$") and not entry:match("checkpoint") then
      local filename = entry:match("^(.+)%.jsonl$")
      local id = journal_ids[filename] or filename:gsub("-", ":")
      if not seen[id] then files[#files + 1] = id; seen[id] = true end
    end
  end
  table.sort(files)
  return files
end

function M.rewrite_compacted_session(session_id, key, summary, tokens_before, recent_msgs,
    details, snapshot_ids, expected_compaction_id, compaction_id)
  return file_ops.rewrite_compacted_session(
    session_id, key, summary, tokens_before, recent_msgs, details,
    snapshot_ids, expected_compaction_id, compaction_id)
end

function M.close()
  return append_cache.close()
end

return M
