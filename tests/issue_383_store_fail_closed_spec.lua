package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

local pass, fail, labels = 0, 0, {}
local function check(ok, label)
  if ok then
    pass = pass + 1
    print("OK:   " .. label)
  else
    fail = fail + 1
    labels[#labels + 1] = label
    print("FAIL: " .. label)
  end
end

if package.config:sub(1, 1) == "\\" then
  print("SKIP: integração de falha chmod do armazenamento — teste POSIX")
  os.exit(0)
end

local tmp = require("tests.helpers.tmp")
local real_execute, real_getenv = os.execute, os.getenv
local test_home = tmp.dir()
os.getenv = function(name)
  if name == "HOME" then return test_home end
  return real_getenv(name)
end

for _, name in ipairs({
  "session.store.common.paths", "session.store.common.fs", "session.store.common",
  "session.store.index_io", "session.store.index", "session.store.writer", "session.store",
}) do
  package.loaded[name] = nil
end
local store = require("session.store")
local chmod_calls = 0
os.execute = function(command)
  if command:match("^chmod 700 ") then
    chmod_calls = chmod_calls + 1
    return nil, "exit", 1
  end
  return real_execute(command)
end

local files, list_error = store.list_transcript_files()
check(files == nil and type(list_error) == "string"
    and list_error:find("chmod", 1, true) ~= nil,
  "listagem de sessões é interrompida quando o diretório não pode ser protegido")
store.list_transcript_files()
check(chmod_calls == 2,
  "listagem não presume proteção após falha anterior de chmod")

local build_manager = require("session.manager.parte_1.init")
local manager = {}
build_manager(manager, {
  generate = {}, store = {ensure_dir = function() return false, "falha de chmod" end},
  state = {}, date_utils = {}, reset_pol = {}, sess_ops = {}, orphan = {},
})
local initialized, init_error = manager.init({})
check(initialized == nil and init_error == "falha de chmod",
  "inicialização interrompe e propaga a falha ao proteger o diretório")

local state = require("session.manager.state")
local orphan = require("session.manager.orphan_scan")
local previous_index, previous_list = state._index, store.list_transcript_files
state._index = {sessions = {}, deleted_sessions = {}}
store.list_transcript_files = function() return nil, "falha de permissões simulada" end
local recovered, orphan_error = orphan.scan()
check(recovered == nil and orphan_error == "falha de permissões simulada",
  "varredura de órfãs propaga falha de armazenamento em vez de continuar")
state._index, store.list_transcript_files = previous_index, previous_list

os.execute, os.getenv = real_execute, real_getenv
tmp.cleanup()
print(string.format("\nISSUE #383 STORE FAIL-CLOSED: %d/%d checks passed", pass, pass + fail))
if fail > 0 then print("FAILED: " .. table.concat(labels, " | ")) end
os.exit(fail == 0 and 0 or 1)
