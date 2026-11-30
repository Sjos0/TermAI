-- session_startup.lua — Valida a dependência de lock antes de iniciar o agente.
local M = {}

function M.init(session, session_config, is_subagent)
  local reset_info, session_error = session.init(session_config)
  if not session_error then return reset_info end

  local message = "[FAIL] Armazenamento de sessões indisponível: " .. session_error
  if is_subagent then error(message, 0) end
  io.write(message .. "\n")
  io.flush()
  os.exit(1)
end

return M
