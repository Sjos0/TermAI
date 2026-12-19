-- Fachada compatível da API de utilitários; implementação separada por domínio.
local M = {}
local modules = {}
modules[1] = require("agent.api.utils.config")
modules[2] = require("agent.api.utils.auth")
modules[3] = require("agent.api.utils.retry")
modules[4] = require("agent.api.utils.tokens")
modules[5] = require("agent.api.utils.tmp")
for _, module in ipairs(modules) do
  for name, value in pairs(module) do M[name] = value end
end
return M
