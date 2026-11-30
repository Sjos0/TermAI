-- session/store/common.lua — Constantes e auxiliares de caminho compartilhados.
local M = {}

local HOME = os.getenv("HOME") or "/data/data/com.termux/files/home"
M.SESSIONS_DIR = HOME .. "/.TermAI/agents/main/sessions"

-- Session IDs are data, never path fragments. Generated IDs use TUI:main:<hex>,
-- while the safe character set also preserves older alphanumeric IDs.
function M.is_valid_session_id(session_id)
  return type(session_id) == "string"
    and session_id ~= ""
    and session_id:match("^[%w_:%-]+$") ~= nil
end

local function shell_quote(value)
  return "'" .. value:gsub("'", "'\\''") .. "'"
end

-- Resolve the directory and candidate in one shell operation. The candidate
-- must remain the exact canonical child path and must not be a symlink.
local cached_sessions_dir
local cached_real_dir

local function resolve_sessions_dir()
  if cached_sessions_dir == M.SESSIONS_DIR then return cached_real_dir end
  cached_sessions_dir = M.SESSIONS_DIR
  cached_real_dir = nil
  local directory = shell_quote(M.SESSIONS_DIR)
  local pipe = io.popen("[ ! -L " .. directory .. " ] && realpath -e -- "
    .. directory .. " 2>/dev/null")
  if not pipe then return nil end
  local path = pipe:read("*l")
  local ok, _, code = pipe:close()
  if ok ~= true or code ~= 0 or not path then return nil end
  cached_real_dir = path
  return path
end

local function is_safe_child(path)
  local quoted = shell_quote(path)
  local pipe = io.popen("[ -d " .. shell_quote(cached_real_dir)
    .. " ] && [ ! -L " .. quoted .. " ] && echo ok")
  local result = pipe and pipe:read("*l") or nil
  if pipe then pipe:close() end
  return result == "ok"
end

function M.prepare_temp_file(path)
  local check = io.popen("test ! -L " .. string.format("%q", path) .. " && echo ok")
  local safe = check and check:read("*l") == "ok"
  if check then check:close() end
  if not safe then return false end
  os.remove(path)
  return true
end

function M.jsonl_path(session_id)
  if not M.is_valid_session_id(session_id) then
    return nil, "session_id inválido"
  end
  local directory = resolve_sessions_dir()
  if not directory then
    return nil, "diretório de sessões inválido ou symlink não permitido"
  end
  local path = directory .. "/" .. session_id:gsub(":", "-") .. ".jsonl"
  if not is_safe_child(path) then
    return nil, "caminho de sessão inválido ou symlink não permitido"
  end
  return path
end

return M
