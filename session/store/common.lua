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

function M.jsonl_path(session_id)
  if not M.is_valid_session_id(session_id) then
    return nil, "session_id inválido"
  end
  return M.SESSIONS_DIR .. "/" .. (session_id:gsub(":", "-")) .. ".jsonl"
end

return M
