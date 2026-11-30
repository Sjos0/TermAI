-- common/paths.lua — Convenções e validação dos caminhos do armazenamento.
local M = {}
local HOME = os.getenv("HOME") or os.getenv("USERPROFILE")
  or "/data/data/com.termux/files/home"
local SEP = package.config:sub(1, 1)
local fs = require("session.store.common.fs")
local resolved_cache = {}
M.PATH_SEP = SEP
M.SESSIONS_DIR = HOME .. SEP .. ".TermAI" .. SEP .. "agents" .. SEP .. "main" .. SEP .. "sessions"

function M.join(...)
  return table.concat({...}, SEP)
end

function M.is_valid_session_id(session_id)
  return type(session_id) == "string" and session_id ~= ""
    and session_id:match("^[%w_:%-]+$") ~= nil
end

function M.encode_session_id(session_id)
  return (session_id:gsub(".", function(char) return string.format("%02x", char:byte()) end))
end

function M.decode_session_id(encoded)
  if type(encoded) ~= "string" or #encoded % 2 ~= 0 or not encoded:match("^[%x]+$") then return nil end
  return (encoded:gsub("..", function(byte) return string.char(tonumber(byte, 16)) end))
end

local function shell_quote(value)
  if SEP == "\\" then return '"' .. value:gsub('"', '""') .. '"' end
  return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function resolve_sessions_dir()
  if fs.path_has_symlink(M.SESSIONS_DIR) then return nil end
  if resolved_cache[M.SESSIONS_DIR] then return resolved_cache[M.SESSIONS_DIR] end
  if SEP == "\\" then
    resolved_cache[M.SESSIONS_DIR] = M.SESSIONS_DIR
    return M.SESSIONS_DIR
  end
  local pipe = io.popen("cd " .. shell_quote(M.SESSIONS_DIR) .. " 2>/dev/null && pwd -P")
  if not pipe then return nil end
  local path = pipe:read("*l")
  local ok, _, code = pipe:close()
  if ok ~= true or code ~= 0 or not path then return nil end
  resolved_cache[M.SESSIONS_DIR] = path
  return path
end

function M.jsonl_path(session_id)
  if not M.is_valid_session_id(session_id) then return nil, "session_id inválido" end
  local directory = resolve_sessions_dir()
  if not directory then return nil, "diretório de sessões inválido ou symlink não permitido" end
  local path = directory .. SEP .. session_id:gsub(":", "-") .. ".jsonl"
  if fs.path_has_symlink(path) then return nil, "caminho de sessão inválido ou symlink não permitido" end
  return path
end

function M.session_journal_dir(session_id)
  if not M.is_valid_session_id(session_id) then return nil end
  return M.join(M.SESSIONS_DIR, ".journal", "session-" .. M.encode_session_id(session_id))
end

function M.session_snapshot_dir(session_id)
  if not M.is_valid_session_id(session_id) then return nil end
  return M.join(M.SESSIONS_DIR, ".snapshots", "session-" .. M.encode_session_id(session_id))
end

function M.index_journal_dir()
  return M.join(M.SESSIONS_DIR, ".index-journal")
end

function M.index_snapshot_dir()
  return M.join(M.SESSIONS_DIR, ".index-snapshots")
end

return M
