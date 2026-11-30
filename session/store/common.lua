-- session/store/common.lua — Constantes e auxiliares de caminho compartilhados.
local M = {}

local HOME = os.getenv("HOME") or "/data/data/com.termux/files/home"
M.SESSIONS_DIR = HOME .. "/.TermAI/agents/main/sessions"

-- Reutiliza caminhos verificados nas gravações repetidas da mesma sessão.
local cached_sessions_dir
local cached_paths = {}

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
local function resolve_session_file(file_name)
  local directory = shell_quote(M.SESSIONS_DIR)
  local name = shell_quote(file_name)
  local command = string.format(
    "[ ! -L %s ] || exit 1; " ..
    "dir=$(realpath -e -- %s 2>/dev/null) || exit 1; " ..
    "[ -d \"$dir\" ] || exit 1; " ..
    "file=\"$dir\"/%s; " ..
    "[ ! -L \"$file\" ] || exit 1; " ..
    "resolved=$(realpath -m -- \"$file\" 2>/dev/null) || exit 1; " ..
    "[ \"$resolved\" = \"$file\" ] || exit 1; " ..
    "printf '%%s\\n' \"$file\"",
    directory, directory, name
  )
  local pipe = io.popen(command, "r")
  if not pipe then return nil end
  local path = pipe:read("*l")
  local ok, _, code = pipe:close()
  if ok ~= true or code ~= 0 then return nil end
  return path
end

function M.jsonl_path(session_id)
  if not M.is_valid_session_id(session_id) then
    return nil, "session_id inválido"
  end
  if cached_sessions_dir ~= M.SESSIONS_DIR then
    cached_sessions_dir = M.SESSIONS_DIR
    cached_paths = {}
  end
  local file_name = session_id:gsub(":", "-") .. ".jsonl"
  if cached_paths[file_name] then return cached_paths[file_name] end
  local path = resolve_session_file(file_name)
  if not path then
    return nil, "caminho de sessão inválido ou symlink não permitido"
  end
  cached_paths[file_name] = path
  return path
end

return M
