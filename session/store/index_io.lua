-- session/store/index_io.lua — I/O e lock transacional do índice.
local json = require("json")
local common = require("session.store.common")
local file_lock = require("session.store.file_lock")

local M = {}
local SESSIONS_FILE = common.SESSIONS_DIR .. "/sessions.json"
local INDEX_LOCK_FILE = SESSIONS_FILE .. ".lock"
local LEGACY_INDEX = common.SESSIONS_DIR .. "/index.json"

local function quote(value)
  return "'" .. value:gsub("'", "'\\''") .. "'"
end

function M.ensure_dir()
  local dir = quote(common.SESSIONS_DIR)
  local ok, _, code = os.execute(
    "mkdir -p " .. dir .. " && [ ! -L " .. dir .. " ] && chmod 700 " .. dir)
  if not ok or code ~= 0 then return false end
  return true
end

local function migrate()
  local f = io.open(SESSIONS_FILE, "r")
  if f then f:close(); return true end
  f = io.open(LEGACY_INDEX, "r")
  if not f then return true end
  f:close()
  return os.rename(LEGACY_INDEX, SESSIONS_FILE) == true
end

local function read_unlocked()
  if not migrate() then return nil, "falha ao migrar o índice legado" end
  local pipe = io.popen("test ! -L " .. quote(SESSIONS_FILE) .. " && echo ok")
  local safe = pipe and pipe:read("*l") == "ok"
  if pipe then pipe:close() end
  if not safe then return nil, "arquivo do índice inválido ou symlink não permitido" end
  local f = io.open(SESSIONS_FILE, "r")
  if not f then return {active = nil, sessions = {}, deleted_sessions = {}} end
  local raw = f:read("*a"); f:close()
  local ok, data = pcall(json.decode, raw)
  if not ok or type(data) ~= "table" then
    return nil, "não foi possível decodificar o índice de sessões"
  end
  if type(data.sessions) ~= "table" then data.sessions = {} end
  if type(data.deleted_sessions) ~= "table" then data.deleted_sessions = {} end
  return data
end

local function write_unlocked(data)
  local tmp = SESSIONS_FILE .. ".tmp"
  if not common.prepare_temp_file(tmp) then return false end
  local f = io.open(tmp, "w")
  if not f then return false end
  local wrote = f:write(json.encode(data))
  local flushed = wrote and f:flush()
  local closed = f:close()
  if not wrote or not flushed or not closed then os.remove(tmp); return false end
  if not os.rename(tmp, SESSIONS_FILE) then os.remove(tmp); return false end
  return true
end

function M.with_lock(callback, should_write)
  if not M.ensure_dir() then return false, "diretório de sessões indisponível" end
  local lock = file_lock.acquire_exclusive(INDEX_LOCK_FILE, 5)
  if not lock then return false, "não foi possível bloquear o índice de sessões" end
  local current
  local ok, result, detail = pcall(function()
    local err
    current, err = read_unlocked()
    if not current then return false, err end
    return callback(current)
  end)
  lock:release()
  if not ok then return false, tostring(result) end
  if result ~= true then return false, detail end
  if should_write and not write_unlocked(current) then
    return false, "falha ao gravar o índice de sessões"
  end
  return true, detail
end

function M.load()
  local data
  local ok, err = M.with_lock(function(current)
    data = current
    return true
  end, false)
  if not ok then return nil, err end
  return data
end

return M
