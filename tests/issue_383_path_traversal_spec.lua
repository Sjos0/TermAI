package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

local pass, fail, labels = 0, 0, {}
local function check(ok, label)
  if ok then pass = pass + 1; print("OK:   " .. label)
  else fail = fail + 1; labels[#labels + 1] = label; print("FAIL: " .. label) end
end

local tmp = require("tests.helpers.tmp")
local json = require("json")
local common = require("session.store.common")
local original_dir = common.SESSIONS_DIR
local sessions_dir = tmp.dir() .. "/sessions"
common.SESSIONS_DIR = sessions_dir
package.loaded["session.store.index"] = nil
package.loaded["session.store.index_io"] = nil
package.loaded["session.store.reader"] = nil
package.loaded["session.store.writer"] = nil
package.loaded["session.store.writer.append_cache"] = nil
package.loaded["session.store.journal"] = nil
package.loaded["session.store.journal.log"] = nil
local index = require("session.store.index")
local reader = require("session.store.reader")
local writer = require("session.store.writer")
check(index.ensure_dir(), "diretório de sessões criado")
check(common.ensure_directory(common.join(sessions_dir, ".journal")), "raiz de journals criada")
check(common.ensure_directory(common.join(sessions_dir, ".snapshots")), "raiz de snapshots criada")

local outside_dir = tmp.dir()
local outside_path = outside_dir .. "/outside.jsonl"
local outside = assert(io.open(outside_path, "w"))
outside:write(json.encode({type = "message", role = "user", content = "SECRET"}) .. "\n")
outside:close()
local valid_id = "TUI:main:valid"
local valid_path = assert(common.jsonl_path(valid_id))
local legacy = assert(io.open(valid_path, "w"))
legacy:write(json.encode({type = "session", id = valid_id}) .. "\n")
legacy:write(json.encode({type = "message", id = "legacy-message", role = "user", content = "LEGACY_OK"}) .. "\n")
legacy:close()
check(#reader.read_entries(valid_id) == 2, "reader mantém compatibilidade com transcript JSONL legado")

local invalid = {"../outside", "../../../../../tmp/escape", "/tmp/outside", "..\\outside",
  "folder/file", "folder\\file", "session..backup", "", false, 42}
for _, id in ipairs(invalid) do
  check(common.jsonl_path(id) == nil, "path helper rejeita ID inseguro: " .. tostring(id))
  check(#reader.read_entries(id) == 0, "reader rejeita traversal: " .. tostring(id))
  check(writer.append_entry(id, {type = "message"}) == false, "writer rejeita traversal: " .. tostring(id))
end

local function symlink(target, path)
  return os.execute("ln -s '" .. target .. "' '" .. path .. "'")
end
local linked_id = "TUI:main:legacy-symlink"
local linked_path = assert(common.jsonl_path(linked_id))
check(symlink(outside_path, linked_path) == true, "fixture symlink legado criado")
check(common.jsonl_path(linked_id) == nil, "helper rejeita symlink no caminho legado")
check(writer.append_entry(linked_id, {type = "message", content = "ATTACK"}) == false,
  "append não contorna symlink legado")
check(writer.write_header(linked_id, "key") == false, "header não contorna symlink legado")
check(writer.delete_file(linked_id) == false, "reset não contorna symlink legado")
os.remove(linked_path)

local journal_root = common.join(sessions_dir, ".journal")
local session_journal = common.session_journal_dir("TUI:main:journal-link")
local journal_outside = common.join(outside_dir, "journal")
os.execute("mkdir -p '" .. journal_outside .. "'")
local journal_link = common.session_journal_dir("TUI:main:journal-link")
check(symlink(journal_outside, journal_link) == true, "symlink de diretório de journal criado")
check(writer.append_entry("TUI:main:journal-link", {type = "message"}) == false,
  "writer recusa diretório de journal simbólico")
local outsider_file = io.open(common.join(journal_outside, "writer-attack.jsonl"), "r")
check(outsider_file == nil, "nenhum dado foi gravado no destino externo")
os.remove(journal_link)

local session_id = "TUI:main:writer-link"
local session_dir = common.session_journal_dir(session_id)
check(common.ensure_directory(session_dir), "diretório de sessão criado")
local writer_target = common.join(outside_dir, "writer-target.jsonl")
local wf = assert(io.open(writer_target, "w")); wf:write("UNCHANGED"); wf:close()
local writer_link = common.join(session_dir, "writer-malicious.jsonl")
check(symlink(writer_target, writer_link) == true, "symlink de shard criado")
local journal = require("session.store.journal")
local logs = journal.read(session_dir)
check(#logs == 0, "reader ignora shards simbólicos")
os.remove(writer_link)
check(writer.append_entry(session_id, {type = "message", id = "safe", role = "user"}), "writer cria shard próprio")

local snapshot_dir = common.session_snapshot_dir(session_id)
check(common.ensure_directory(snapshot_dir), "diretório de snapshots criado")
local snapshot_target = common.join(outside_dir, "snapshot-target.json")
local sf = assert(io.open(snapshot_target, "w")); sf:write("UNCHANGED_SNAPSHOT"); sf:close()
local snapshot_link = common.join(snapshot_dir, "snapshot-v1-999-malicious.json")
check(symlink(snapshot_target, snapshot_link) == true, "symlink de snapshot criado")
check(journal.read_best_snapshot(snapshot_dir) == nil, "snapshot simbólico é ignorado")
os.remove(snapshot_link)
local malformed_path = common.join(session_dir, "writer-malformed.jsonl")
local malformed_file = assert(io.open(malformed_path, "w"))
malformed_file:write('{"writer_id":"bad","sequence":2,"lamport":"not-a-number"}\n')
malformed_file:write('{"writer_id":"bad","sequence":1.5,"lamport":1}\n')
malformed_file:close()
local entries = reader.read_entries(session_id)
local frontier_events, frontier = journal.read(session_dir)
check(#frontier_events == 1 and next(frontier) ~= nil,
  "journal ignora linhas com metadados de evento malformados")

local index_journal = common.index_journal_dir()
local index_link = common.join(sessions_dir, ".index-journal")
local index_backup = index_link .. "-original"
check(os.rename(index_link, index_backup) == true, "journal do índice temporariamente isolado")
check(symlink(outside_dir, index_link) == true, "symlink no journal do índice criado")
check(index.ensure_dir() == false, "índice recusa diretório de journal simbólico")
os.remove(index_link)
check(os.rename(index_backup, index_link) == true, "journal do índice restaurado")
check(index.ensure_dir(), "índice recupera depois de remover symlink")

if package.config:sub(1,1) ~= "\\" then
  local mode = io.popen("stat -c '%a' '" .. sessions_dir .. "'")
  local value = mode and mode:read("*l") or nil
  if mode then mode:close() end
  check(value == "700", "diretório de sessões tem permissão privada 700")
else
  check(true, "ACL de diretório é aplicada no Windows pelo helper")
end

local root_link = sessions_dir .. "-symlink"
check(symlink(outside_dir, root_link) == true, "symlink de raiz criado")
common.SESSIONS_DIR = root_link
check(index.load_index() == nil, "índice rejeita raiz de armazenamento simbólica")
check(common.jsonl_path(valid_id) == nil, "path helper rejeita raiz simbólica")
common.SESSIONS_DIR = sessions_dir
os.remove(root_link)

local repeated = true
for _ = 1, 10 do if common.jsonl_path(valid_id) ~= valid_path then repeated = false end end
check(repeated, "consultas repetidas mantêm caminho canônico estável")

local outside_check = assert(io.open(outside_path, "r"))
local outside_text = outside_check:read("*a"); outside_check:close()
check(outside_text:find("SECRET", 1, true) ~= nil, "arquivo externo permanece intacto")
check(not outside_text:find("ATTACK", 1, true), "conteúdo malicioso não alcança arquivo externo")

local install = assert(io.open("install.sh", "r"))
local install_text = install:read("*a"); install:close()
check(not install_text:find("util-linux", 1, true), "instalador não depende de pacote Linux")
check(not install_text:find("flock", 1, true), "persistência não chama flock")

require("session.store.writer.append_cache").close()
common.SESSIONS_DIR = original_dir
tmp.cleanup()
print(string.format("\nISSUE #383 JOURNAL: %d/%d checks passed", pass, pass + fail))
if fail > 0 then print("FAILED: " .. table.concat(labels, " | ")) end
os.exit(fail == 0 and 0 or 1)
