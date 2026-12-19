-- Fachada do armazenamento privado de credenciais do Gateway.
local state = require("agent.gateway.store.state")
local persistence = require("agent.gateway.store.persistence")
local credentials = require("agent.gateway.store.credentials")
local M = {}
function M.configure(file_path) state.configure(file_path) end
M.load, M.save = persistence.load, persistence.save
for _, name in ipairs({ "issue", "authenticate", "rotate", "revoke", "list_devices" }) do
  M[name] = credentials[name]
end
return M
