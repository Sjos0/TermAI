-- common.lua — Fachada compatível do armazenamento.
local M = require("session.store.common.paths")
for key, value in pairs(require("session.store.common.fs")) do
  if M[key] == nil then M[key] = value end
end
return M
