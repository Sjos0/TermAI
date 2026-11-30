-- header.lua — Cria header novo ou migra transcripts legados.
local json = require("json")
local common = require("session.store.common")
local file_lock = require("session.store.file_lock")
local with_exclusive = require("session.store.writer.file_ops.with_exclusive")
local write_atomic = require("session.store.writer.file_ops.write_atomic")
local M = {}

function M.write_header(session_id, key)
  local path = common.jsonl_path(session_id)
  if not path then return false end
  local read_lock = file_lock.acquire_shared(path)
  if not read_lock then return false end
  local first_file = io.open(path, "r")
  local first = first_file and first_file:read("*l") or nil
  if first_file then first_file:close() end
  read_lock:release()
  if first and first ~= "" then
    local ok, entry = pcall(json.decode, first)
    if ok and entry and entry.type == "session" then return false end
  end

  return with_exclusive(session_id, function(current_path)
    local content = ""
    local existing = io.open(current_path, "r")
    if existing then
      content = existing:read("*a") or ""
      existing:close()
    end
    local first = content:match("^(.-)\n") or content
    if first ~= "" then
      local ok, entry = pcall(json.decode, first)
      if ok and entry and entry.type == "session" then return false end
    end
    local header = json.encode({
      type = "session",
      version = 1,
      id = session_id,
      key = key,
      timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    }) .. "\n"
    return write_atomic(current_path, header .. content)
  end)
end

return M.write_header
