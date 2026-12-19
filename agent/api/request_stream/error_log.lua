-- Fachada compatível para formatação, persistência e retry de erros da API.
local M = {}
local modules = {}
modules[1] = require("agent.api.request_stream.error_log.format")
modules[2] = require("agent.api.request_stream.error_log.store")
modules[3] = require("agent.api.request_stream.error_log.retry")
for _, module in ipairs(modules) do
  for name, value in pairs(module) do M[name] = value end
end
return M
