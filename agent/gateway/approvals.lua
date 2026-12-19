-- Fachada pública para decisões remotas e backend cooperativo de aprovações.
local store = require("agent.gateway.approvals.store")
local backend = require("agent.gateway.approvals.backend")
local M = {}
for _, name in ipairs({ "decide", "get", "pending_for", "expire_all", "pending_count" }) do
  M[name] = store[name]
end
for _, name in ipairs({ "ask_tool", "ask_bash", "configure", "backends" }) do
  M[name] = backend[name]
end
return M
