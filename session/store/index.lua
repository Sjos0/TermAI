-- session/store/index.lua — Operações concorrentes sobre sessions.json.
local io_ops = require("session.store.index_io")
local M = {}

local function find_session(index, id)
  for _, session in ipairs(index.sessions or {}) do
    if session.id == id then return session end
  end
end

local function merge_session(current, incoming)
  local current_time = current.updated_at or current.last_activity or ""
  local incoming_time = incoming.updated_at or incoming.last_activity or ""
  if incoming_time > current_time then
    for key, value in pairs(incoming) do
      if key ~= "msg_count" and key ~= "compaction_count" then
        current[key] = value
      end
    end
  end
  if not current.key then current.key = incoming.key end
end

function M.ensure_dir()
  return io_ops.ensure_dir()
end

function M.load_index()
  return io_ops.load()
end

-- Snapshots são mesclados sob lock; nunca apagam sessões nem regredem contadores.
function M.save_index(data)
  if type(data) ~= "table" or type(data.sessions) ~= "table" then return false end
  return io_ops.with_lock(function(current)
    current.deleted_sessions = current.deleted_sessions or {}
    local by_id = {}
    for _, session in ipairs(current.sessions) do
      if session.id then by_id[session.id] = session end
    end
    for _, incoming in ipairs(data.sessions) do
      if incoming.id and not current.deleted_sessions[incoming.id] then
        local existing = by_id[incoming.id]
        if existing then
          merge_session(existing, incoming)
        else
          local copy = {}
          for key, value in pairs(incoming) do copy[key] = value end
          current.sessions[#current.sessions + 1] = copy
          by_id[incoming.id] = copy
        end
      end
    end
    if not current.active and data.active and by_id[data.active] then
      current.active = data.active
    end
    return true
  end, true)
end

function M.update_session(session_id, updater)
  if type(session_id) ~= "string" or type(updater) ~= "function" then return false end
  local updated
  local ok = io_ops.with_lock(function(current)
    local session = find_session(current, session_id)
    if not session then return false, "sessão não encontrada no índice" end
    updater(session)
    updated = {}
    for key, value in pairs(session) do updated[key] = value end
    return true
  end, true)
  return ok, updated
end

function M.set_active(session_id)
  if type(session_id) ~= "string" then return false end
  return io_ops.with_lock(function(current)
    if not find_session(current, session_id) then return false, "sessão ativa não existe no índice" end
    current.active = session_id
    return true
  end, true)
end

function M.remove_session(session_id)
  if type(session_id) ~= "string" then return false end
  return io_ops.with_lock(function(current)
    current.deleted_sessions = current.deleted_sessions or {}
    current.deleted_sessions[session_id] = os.date("!%Y-%m-%dT%H:%M:%SZ")
    for i = #current.sessions, 1, -1 do
      if current.sessions[i].id == session_id then table.remove(current.sessions, i) end
    end
    if current.active == session_id then
      local latest
      for _, session in ipairs(current.sessions) do
        local stamp = session.last_activity or session.updated_at or session.created_at or ""
        if not latest or stamp > latest.stamp then
          latest = {id = session.id, stamp = stamp}
        end
      end
      current.active = latest and latest.id or nil
    end
    return true
  end, true)
end

return M
