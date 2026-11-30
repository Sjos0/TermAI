-- with_exclusive.lua — Executa mutações sob lock exclusivo do transcript.
local common = require("session.store.common")
local file_lock = require("session.store.file_lock")
local append_cache = require("session.store.writer.append_cache")

return function(session_id, operation)
  local path = common.jsonl_path(session_id)
  if not path then return false end
  append_cache.close(session_id)
  local lock = file_lock.acquire_exclusive(path)
  if not lock then return false end
  if common.jsonl_path(session_id) ~= path then
    lock:release()
    return false
  end
  local ok, result, detail = pcall(operation, path)
  lock:release()
  if not ok then return false end
  return result == true, detail
end
