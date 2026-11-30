-- session/store/writer/file_ops.lua — Operações que substituem ou removem transcripts.
local json = require("json")
local common = require("session.store.common")
local file_lock = require("session.store.file_lock")
local append_cache = require("session.store.writer.append_cache")
local M = {}

local function with_exclusive(session_id, operation)
  local path = common.jsonl_path(session_id)
  if not path then return false end
  append_cache.close(session_id)
  local lock = file_lock.acquire_exclusive(path)
  if not lock then return false end
  if common.jsonl_path(session_id) ~= path then
    lock:release()
    return false
  end
  local ok, result = pcall(operation, path)
  lock:release()
  return ok and result == true
end

local function write_atomic(path, content)
  local tmp_file = path .. ".tmp"
  if not common.prepare_temp_file(tmp_file) then return false end
  local file = io.open(tmp_file, "w")
  if not file then return false end
  local wrote = file:write(content)
  local flushed = wrote and file:flush()
  local closed = file:close()
  if not wrote or not flushed or not closed then
    os.remove(tmp_file)
    return false
  end
  if not os.rename(tmp_file, path) then
    os.remove(tmp_file)
    return false
  end
  return true
end

function M.write_header(session_id, key)
  local path = common.jsonl_path(session_id)
  if not path then return false end
  local first_file = io.open(path, "r")
  if first_file then
    local first = first_file:read("*l")
    first_file:close()
    if first and first ~= "" then
      local ok, entry = pcall(json.decode, first)
      if ok and entry and entry.type == "session" then return false end
    end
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

function M.delete_file(session_id)
  return with_exclusive(session_id, function(path)
    return os.remove(path) == true
  end)
end

function M.rewrite_compacted_session(session_id, key, summary, tokens_before, recent_msgs, details)
  if not recent_msgs or #recent_msgs == 0 then return false end
  if not require("session.store.index").ensure_dir() then return false end

  return with_exclusive(session_id, function(path)
    local lines = {}
    lines[#lines + 1] = json.encode({
      type = "session",
      version = 1,
      id = session_id,
      key = key,
      timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    })
    local comp_entry = {
      type = "compaction",
      id = "comp_" .. os.time(),
      summary = summary or "Contexto anterior compactado.",
      tokens_before = tokens_before or 0,
      timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    }
    if details then comp_entry.details = details end
    lines[#lines + 1] = json.encode(comp_entry)

    for i = 2, #recent_msgs do
      local msg = recent_msgs[i]
      if msg then
        local entry = {
          type = "message",
          id = msg.id or ("msg_" .. os.time() .. "_" .. i),
          role = msg.role,
          content = msg.content,
          tokens = msg.tokens or 0,
          timestamp = msg.timestamp or os.date("!%Y-%m-%dT%H:%M:%SZ"),
          tool_calls = msg.tool_calls,
          tool_call_id = msg.tool_call_id,
          reasoning = msg.reasoning,
        }
        if msg.pasted_texts then entry.pasted_texts = msg.pasted_texts end
        lines[#lines + 1] = json.encode(entry)
      end
    end
    return write_atomic(path, table.concat(lines, "\n") .. "\n")
  end)
end

return M
