-- Listar conversas não pode custar uma listagem completa por conversa.
package.path = "./?.lua;" .. package.path
local lists = 0
local items = {}
for i = 1, 50 do items[i] = { id = "s" .. i, last_activity = i } end
package.loaded["session"] = { list = function() lists = lists + 1; return items end }
package.loaded["models"] = {}
package.loaded["session.store"] = { read_messages = function()
  return { { role = "user", content = "oi" },
    { role = "tool", tool_call_id = "a", content = "TOKEN=ghp_abcdefghijklmnopqrstuvwxyz123456" } }
end }
local out = require("agent.runtime.app_facade").sessions()
assert(#out == 50 and out[1].title == "oi")
assert(lists == 1, "session.list chamado " .. lists .. " vezes")
assert(not out[1].preview:find("abcdefghij", 1, true), "segredo na prévia")
print("OK app_sessions_custo_spec")
