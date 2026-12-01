-- flush_index.lua — Gerencia o índice de flush para o memory flush.
local state       = require("session.manager.state")
local session_ops = require("session.manager.session_ops")
local store       = require("session.store")
local M = {}

local function get_flush_index()
  local s = session_ops.find_session(state._current)
  return s and s.last_flush_index or nil
end

local function get_flush_anchor()
  local s = session_ops.find_session(state._current)
  return s and s.last_flush_message_id or nil
end

local function save_flush_index(idx, messages)
  local s = session_ops.find_session(state._current)
  if s then
    local ok, updated = store.update_session(state._current, function(entry)
      entry.last_flush_index = idx
      local last = messages and messages[idx]
      entry.last_flush_message_id = last and last._session_entry_id or nil
    end)
    if ok and updated then
      for key, value in pairs(updated) do s[key] = value end
    end
  end
end

M.get_flush_index  = get_flush_index
M.get_flush_anchor = get_flush_anchor
M.save_flush_index = save_flush_index
return M
