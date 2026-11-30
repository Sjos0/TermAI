-- index.lua — API do índice baseada em eventos incrementais.
local io_ops = require("session.store.index_io")
local M = {}

local function find_session(index, id)
  for _, session in ipairs(index.sessions or {}) do
    if session.id == id then return session end
  end
end

local function copy_table(source)
  local result = {}
  for key, value in pairs(source or {}) do result[key] = value end
  return result
end

function M.ensure_dir()
  return io_ops.ensure_dir()
end

function M.load_index()
  return io_ops.load()
end

function M.save_index(data)
  if type(data) ~= "table" or type(data.sessions) ~= "table" then return false end
  local current = io_ops.load()
  if not current then return false end
  local known = {}
  for _, session in ipairs(current.sessions) do known[session.id] = true end
  for _, incoming in ipairs(data.sessions) do
    if incoming.id and not known[incoming.id]
        and not current.deleted_sessions[incoming.id] then
      local ok = io_ops.append_event({type = "session_created", session = copy_table(incoming)})
      if not ok then return false end
      known[incoming.id] = true
    end
  end
  if not current.active and data.active and known[data.active] then
    return io_ops.append_event({type = "active_changed", session_id = data.active})
  end
  return true
end

function M.update_session(session_id, updater)
  if type(session_id) ~= "string" or type(updater) ~= "function" then return false end
  local current = io_ops.load()
  local session = current and find_session(current, session_id)
  if not session then return false, "sessão não encontrada no índice" end
  local before, after = copy_table(session), copy_table(session)
  local ok, err = pcall(updater, after)
  if not ok then return false, tostring(err) end
  local patch, increments, remove = {}, {}, {}
  for key, value in pairs(before) do
    if after[key] == nil then
      remove[#remove + 1] = key
    elseif value ~= after[key] then
      if (key == "msg_count" or key == "compaction_count")
          and type(after[key]) == "number" and after[key] == (value or 0) + 1 then
        increments[key] = 1
      else
        patch[key] = after[key]
      end
    end
  end
  for key, value in pairs(after) do
    if before[key] == nil and value ~= nil then patch[key] = value end
  end
  local saved, save_error = io_ops.append_event({
    type = "session_patch", session_id = session_id,
    patch = patch, increments = increments, remove = remove,
  })
  if not saved then return false, save_error end
  local refreshed = io_ops.load()
  local latest = refreshed and find_session(refreshed, session_id)
  if not latest then return false, "sessão removida durante a atualização" end
  return true, copy_table(latest)
end

function M.set_active(session_id)
  if type(session_id) ~= "string" then return false end
  local current = io_ops.load()
  if not current or current.deleted_sessions[session_id] or not find_session(current, session_id) then
    return false, "sessão ativa não existe no índice"
  end
  return io_ops.append_event({type = "active_changed", session_id = session_id})
end

function M.remove_session(session_id)
  if type(session_id) ~= "string" then return false end
  return io_ops.append_event({
    type = "session_deleted", session_id = session_id,
    timestamp = os.date("!%Y-%m-%dT%H:%M:%S"),
  })
end

return M
