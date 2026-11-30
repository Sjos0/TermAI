-- Cache de um descritor de append para o transcript ativo.
-- O descritor aberto não segue symlinks se o nome do arquivo for substituído.
local json = require("json")
local common = require("session.store.common")
local file_lock = require("session.store.file_lock")
local M = {}

local active_id
local active_dir
local active_file
local active_lock
local active_path

local function close_active()
  if active_file then
    pcall(function()
      active_file:flush()
      active_file:close()
    end)
  end
  if active_lock then active_lock:release() end
  active_id, active_dir, active_file, active_lock, active_path = nil, nil, nil, nil, nil
end

function M.close(session_id)
  if active_file and (session_id == nil or active_id == session_id) then
    close_active()
  end
end

local function open_session(session_id)
  local path = common.jsonl_path(session_id)
  if not path then return nil end
  local lock = file_lock.acquire_shared(path)
  if not lock then return nil end
  if common.jsonl_path(session_id) ~= path then
    lock:release()
    return nil
  end
  local file = io.open(path, "a")
  if not file then
    lock:release()
    return nil
  end
  active_id = session_id
  active_dir = common.SESSIONS_DIR
  active_path = path
  active_file = file
  active_lock = lock
  return file
end

function M.append(session_id, entry)
  if not common.is_valid_session_id(session_id) then return false end
  if not active_file or active_id ~= session_id or active_dir ~= common.SESSIONS_DIR then
    close_active()
    if not open_session(session_id) then return false end
  end

  local ok = pcall(function()
    local wrote, write_err = active_file:write(json.encode(entry) .. "\n")
    if not wrote then error(write_err or "falha ao gravar transcript") end
    local flushed, flush_err = active_file:flush()
    if not flushed then error(flush_err or "falha ao descarregar transcript") end
  end)
  if not ok then
    close_active()
    return false
  end
  return true
end

return M
