-- compact.lua — Reescreve transcript sob lock exclusivo entre processos.
local json = require("json")
local common = require("session.store.common")
local with_exclusive = require("session.store.writer.file_ops.with_exclusive")
local write_atomic = require("session.store.writer.file_ops.write_atomic")

return function(session_id, key, summary, tokens_before, recent_msgs, details)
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
