-- Estado privado do token store; o caminho fica separado dos journals de sessão.
local paths = require("session.store.common.paths")
local M = { devices = {}, loaded = false }
local home = os.getenv("HOME") or os.getenv("USERPROFILE") or "/data/data/com.termux/files/home"
M.directory = paths.join(home, ".TermAI", "gateway")
M.file_path = paths.join(M.directory, "tokens.json")

function M.configure(file_path)
  M.file_path = file_path
  local separator = package.config:sub(1, 1)
  M.directory = file_path:match("^(.*)" .. separator .. "[^" .. separator .. "]+$") or "."
  M.devices, M.loaded = {}, false
end
return M
