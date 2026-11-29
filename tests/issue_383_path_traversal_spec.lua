package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

local pass, fail = 0, 0
local function check(ok, label)
  if ok then
    pass = pass + 1
    print("OK:   " .. label)
  else
    fail = fail + 1
    print("FAIL: " .. label)
  end
end

local tmp = require("tests.helpers.tmp")
local json = require("json")
local common = require("session.store.common")
local reader = require("session.store.reader")
local writer = require("session.store.writer")
local original_dir = common.SESSIONS_DIR
local sessions_dir = tmp.dir() .. "/sessions"
os.execute("mkdir -p '" .. sessions_dir .. "'")
common.SESSIONS_DIR = sessions_dir

local outside_path = tmp.dir() .. "/outside.jsonl"
local outside_content = json.encode({
  type = "message", role = "user", content = "PATH_TRAVERSAL_SECRET",
}) .. "\n"
local outside = assert(io.open(outside_path, "w"))
outside:write(outside_content)
outside:close()

local valid_id = "TUI:main:abcdef"
local valid_path = assert(common.jsonl_path(valid_id))
local valid_file = assert(io.open(valid_path, "w"))
valid_file:write(json.encode({type = "session", id = valid_id}) .. "\n")
valid_file:write(json.encode({type = "message", role = "user", content = "SAFE_SESSION_HISTORY"}) .. "\n")
valid_file:close()

check(common.is_valid_session_id(valid_id), "ID gerado TUI:main:<hex> permanece válido")
check(common.is_valid_session_id("past-session"), "ID legado alfanumérico permanece válido")
check(valid_path == sessions_dir .. "/TUI-main-abcdef.jsonl", "ID válido resolve dentro do diretório de sessões")

local invalid_ids = {
  "../outside",
  "../../../../../../tmp/bughunter_probe",
  "/tmp/outside",
  "..\\outside",
  "folder/file",
  "folder\\file",
  "session..backup",
  "",
  false,
  42,
}
for _, id in ipairs(invalid_ids) do
  local path = common.jsonl_path(id)
  check(path == nil, "ID inseguro rejeitado: " .. tostring(id))
  check(#reader.read_entries(id) == 0, "leitura não escapa para ID: " .. tostring(id))
  check(writer.append_entry(id, {type = "message"}) == false,
    "escrita também rejeita ID: " .. tostring(id))
end

local safe_entries = reader.read_entries(valid_id)
check(#safe_entries == 2 and safe_entries[2].content == "SAFE_SESSION_HISTORY",
  "leitura de sessão válida continua funcionando")

local traversal_entries = reader.read_entries("../outside")
check(#traversal_entries == 0, "reader não lê fixture JSONL fora do diretório")
local outside_check = assert(io.open(outside_path, "r"))
local outside_after = outside_check:read("*a")
outside_check:close()
check(outside_after == outside_content, "fixture externo permanece inalterado")

-- Confirma o comportamento na fronteira pública da ferramenta, não apenas no path helper.
local original_session = package.loaded.session
local original_store = package.loaded["session.store"]
package.loaded.session = {current = function() return valid_id end}
package.loaded["session.store"] = {read_entries = reader.read_entries}
local registered = {}
require("tools.sessions").register({
  register = function(name, description, handler)
    registered[name] = handler
  end,
})
local history = registered.sessions_history
local blocked = history({session_id = "../outside"})
check(type(blocked) == "string" and blocked:sub(1, 6) == "[FAIL]",
  "sessions_history retorna falha de protocolo para traversal")
check(not blocked:find("PATH_TRAVERSAL_SECRET", 1, true),
  "sessions_history não revela conteúdo externo")
local allowed = history({session_id = valid_id})
check(allowed:find("SAFE_SESSION_HISTORY", 1, true) ~= nil,
  "sessions_history mantém leitura de ID válido")

package.loaded.session = original_session
package.loaded["session.store"] = original_store
common.SESSIONS_DIR = original_dir
os.remove(outside_path)
tmp.cleanup()

print(string.format("\nISSUE #383: %d/%d checks passed", pass, pass + fail))
os.exit(fail == 0 and 0 or 1)
