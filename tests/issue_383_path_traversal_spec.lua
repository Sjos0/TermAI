package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

local pass, fail = 0, 0
local failed_labels = {}
local function check(ok, label)
  if ok then
    pass = pass + 1
    print("OK:   " .. label)
  else
    fail = fail + 1
    failed_labels[#failed_labels + 1] = label
    print("FAIL: " .. label)
  end
end

local tmp = require("tests.helpers.tmp")
local json = require("json")
local common = require("session.store.common")
local reader = require("session.store.reader")
local writer = require("session.store.writer")
local file_lock = require("session.store.file_lock")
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
-- O append do transcript reutiliza o descritor aberto: sem subprocesso por mensagem.
local cached_id = "TUI:main:append-cache"
local cached_path = sessions_dir .. "/TUI-main-append-cache.jsonl"
local external_append_path = tmp.dir() .. "/append_target.jsonl"
local external_append = assert(io.open(external_append_path, "w"))
external_append:write("EXTERNAL_APPEND_UNCHANGED")
external_append:close()
check(file_lock.available(), "flock disponível para coordenar gravações")
local popen_count = 0
local original_popen = io.popen
io.popen = function(command, ...)
  popen_count = popen_count + 1
  return original_popen(command, ...)
end
check(writer.append_entry(cached_id, {type = "message", content = "first"}),
  "primeira gravação abre e valida o transcript")
for _ = 1, 25 do
  check(writer.append_entry(cached_id, {type = "message", content = "cached"}),
    "gravação seguinte reutiliza o descritor aberto")
end
check(popen_count == 3, "26 gravações usam três processos apenas na abertura do transcript")
os.remove(cached_path)
local cached_link = os.execute("ln -s '" .. external_append_path .. "' '" .. cached_path .. "'")
check(cached_link == true, "symlink substituto criado após a abertura do descritor")
check(writer.append_entry(cached_id, {type = "message", content = "must-not-follow-link"}),
  "descritor aberto continua gravando sem seguir o symlink substituto")
local external_append_check = assert(io.open(external_append_path, "r"))
check(external_append_check:read("*a") == "EXTERNAL_APPEND_UNCHANGED",
  "append em cache não altera o destino externo do symlink")
external_append_check:close()
check(popen_count == 3, "substituição por symlink não cria novo subprocesso")
io.popen = original_popen
require("session.store.writer.append_cache").close(cached_id)
os.remove(cached_path)

-- Outro processo pode anexar, mas não pode compactar/remover enquanto o cache está aberto.
local locked_id = "TUI:main:cross-process-lock"
local locked_path = sessions_dir .. "/TUI-main-cross-process-lock.jsonl"
check(writer.append_entry(locked_id, {type = "message", content = "before-lock"}),
  "transcript de concorrência criado")
local other_process_lock = file_lock.acquire_shared(locked_path)
check(other_process_lock ~= nil, "segunda instância adquire lock compartilhado")
local other_writer = assert(io.open(locked_path, "a"))
other_writer:write(json.encode({type = "message", content = "other-process-append"}) .. "\n")
other_writer:close()
check(writer.rewrite_compacted_session(locked_id, "key", "summary", 10,
  {{role = "system"}, {role = "user", content = "kept"}}) == false,
  "compactação não substitui arquivo usado por outra instância")
local locked_entries = reader.read_entries(locked_id)
check(locked_entries[#locked_entries].content == "other-process-append",
  "gravação da outra instância continua no transcript atual")
other_process_lock:release()
check(writer.rewrite_compacted_session(locked_id, "key", "summary", 10,
  {{role = "system"}, {role = "user", content = "kept"}}),
  "compactação prossegue após liberação do lock concorrente")
check(writer.append_entry(locked_id, {type = "message", content = "after-compaction"}),
  "append reabre o novo arquivo após compactação")
local compacted_entries = reader.read_entries(locked_id)
check(compacted_entries[#compacted_entries].content == "after-compaction",
  "nova gravação fica no arquivo substituto, não no inode antigo")

local delete_lock = file_lock.acquire_shared(locked_path)
check(delete_lock ~= nil, "outra instância mantém o transcript aberto")
check(writer.delete_file(locked_id) == false,
  "exclusão não remove transcript usado por outra instância")
check(#reader.read_entries(locked_id) > 0,
  "transcript permanece disponível quando a exclusão é bloqueada")
delete_lock:release()
check(writer.delete_file(locked_id) == true,
  "exclusão ocorre depois que a outra instância libera o lock")

-- O diretório só usa realpath uma vez; consultas repetidas validam o filho.
local original_popen = io.popen
local realpath_calls = 0
io.popen = function(command, ...)
  if command:find("realpath", 1, true) then realpath_calls = realpath_calls + 1 end
  return original_popen(command, ...)
end
for _ = 1, 25 do
  check(common.jsonl_path(valid_id) == valid_path,
    "consulta repetida mantém o caminho seguro")
end
io.popen = original_popen
check(realpath_calls == 0, "consultas repetidas não repetem realpath")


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

-- Um nome de sessão válido não pode transformar um symlink em acesso externo.
local symlink_id = "TUI:main:symlink"
local symlink_path = assert(common.jsonl_path(symlink_id))
local linked = os.execute("ln -s '" .. outside_path .. "' '" .. symlink_path .. "'")
check(linked == true, "fixture de symlink externo criado")
check(common.jsonl_path(symlink_id) == nil,
  "helper rejeita symlink mesmo com session_id válido")
check(#reader.read_entries(symlink_id) == 0,
  "reader não segue symlink externo")
check(#reader.read_active_entries(symlink_id) == 0,
  "reader ativo não segue symlink externo")
check(writer.append_entry(symlink_id, {type = "message", content = "ATTACK"}) == false,
  "append retorna falha controlada para symlink externo")
check(writer.write_header(symlink_id, "key") == false,
  "write_header rejeita symlink externo")
check(writer.rewrite_compacted_session(symlink_id, "key", "summary", 1,
  {{role = "system"}, {role = "user", content = "ATTACK"}}) == false,
  "rewrite rejeita symlink externo")
check(writer.delete_file(symlink_id) == false,
  "delete_file não remove destino externo via symlink")
os.remove(symlink_path)

-- Os arquivos temporários também não podem seguir symlinks preexistentes.
local temp_target = tmp.dir() .. "/temp_target.jsonl"
local target_file = assert(io.open(temp_target, "w"))
target_file:write("EXTERNAL_DATA_UNCHANGED")
target_file:close()
local compact_tmp = valid_path .. ".tmp"
local compact_linked = os.execute("ln -s '" .. temp_target .. "' '" .. compact_tmp .. "'")
check(compact_linked == true, "fixture de symlink no temporário da sessão criado")
check(writer.rewrite_compacted_session(valid_id, "key", "summary", 1,
  {{role = "system"}, {role = "user", content = "new"}}) == false,
  "compactação recusa symlink preexistente no .tmp")
local target_check = assert(io.open(temp_target, "r"))
check(target_check:read("*a") == "EXTERNAL_DATA_UNCHANGED",
  "compactação não sobrescreve o destino externo")
target_check:close()
os.remove(compact_tmp)

local index = require("session.store.index")
local index_tmp = sessions_dir .. "/sessions.json.tmp"
local index_linked = os.execute("ln -s '" .. temp_target .. "' '" .. index_tmp .. "'")
check(index_linked == true, "fixture de symlink no temporário do índice criado")
check(index.save_index({active = "bad", sessions = {}}) == false,
  "save_index recusa symlink preexistente no .tmp")
local index_target_check = assert(io.open(temp_target, "r"))
check(index_target_check:read("*a") == "EXTERNAL_DATA_UNCHANGED",
  "save_index não sobrescreve o destino externo")
index_target_check:close()
os.remove(index_tmp)

-- Symlinks internos também são rejeitados: cada sessão deve ser arquivo próprio.
local internal_link_id = "TUI:main:internal-link"
local internal_link_path = assert(common.jsonl_path(internal_link_id))
local internal_linked = os.execute("ln -s '" .. valid_path .. "' '" .. internal_link_path .. "'")
check(internal_linked == true, "fixture de symlink interno criado")
check(common.jsonl_path(internal_link_id) == nil,
  "helper rejeita symlink mesmo quando o alvo está dentro do diretório")
check(#reader.read_entries(internal_link_id) == 0,
  "reader não segue symlink interno")
check(writer.append_entry(internal_link_id, {type = "message"}) == false,
  "writer não grava por symlink interno")
os.remove(internal_link_path)

-- Links simbólicos quebrados também não podem ser tratados como arquivo novo.
local dangling_id = "TUI:main:dangling"
local dangling_path = assert(common.jsonl_path(dangling_id))
local dangling_linked = os.execute("ln -s '" .. outside_path .. ".missing' '" .. dangling_path .. "'")
check(dangling_linked == true, "fixture de symlink quebrado criado")
check(common.jsonl_path(dangling_id) == nil,
  "helper rejeita symlink quebrado")
check(writer.append_entry(dangling_id, {type = "message"}) == false,
  "writer não substitui nem segue symlink quebrado")
os.remove(dangling_path)

-- O diretório de sessões não deve permitir que outros usuários plantem links.
local index = require("session.store.index")
check(index.ensure_dir(), "ensure_dir mantém o diretório de sessões disponível")
local mode_pipe = io.popen("stat -c '%a' '" .. sessions_dir .. "'")
local directory_mode = mode_pipe and mode_pipe:read("*l") or nil
if mode_pipe then mode_pipe:close() end
check(directory_mode == "700", "diretório de sessões fica restrito ao usuário")

-- load_index não pode ler índice externo quando SESSIONS_DIR é symlink.
local external_index_dir = tmp.dir() .. "/external_index"
os.execute("mkdir -p '" .. external_index_dir .. "'")
local external_index = assert(io.open(external_index_dir .. "/sessions.json", "w"))
external_index:write('{"active":"outside","sessions":[{"id":"outside"}]}')
external_index:close()
-- Também rejeita um SESSIONS_DIR que seja ele próprio um symlink.
local original_sessions_dir = common.SESSIONS_DIR
local root_link = sessions_dir .. "-link"
local root_linked = os.execute("ln -s '" .. external_index_dir .. "' '" .. root_link .. "'")
check(root_linked == true, "fixture de diretório symlink criado")
common.SESSIONS_DIR = root_link
check(common.jsonl_path(valid_id) == nil, "helper rejeita SESSIONS_DIR simbólico")
check(index.ensure_dir() == false, "ensure_dir não altera diretório apontado por symlink")
local original_index_module = package.loaded["session.store.index"]
package.loaded["session.store.index"] = nil
local linked_index = require("session.store.index")
local rejected_index = linked_index.load_index()
package.loaded["session.store.index"] = original_index_module
check(rejected_index.active == nil and #rejected_index.sessions == 0,
  "load_index não lê índice fora de SESSIONS_DIR")
common.SESSIONS_DIR = original_sessions_dir
os.remove(root_link)

-- Mesmo com o diretório já canonicalizado, substituir a pasta por symlink deve falhar.
local moved_sessions_dir = sessions_dir .. "-moved"
local moved_ok = os.rename(sessions_dir, moved_sessions_dir)
check(moved_ok == true, "diretório de sessões pode ser movido para fixture")
local replaced_root = os.execute("ln -s '" .. external_index_dir .. "' '" .. sessions_dir .. "'")
check(replaced_root == true, "symlink substituto do diretório original criado")
check(common.jsonl_path(valid_id) == nil,
  "cache do diretório não permite substituição posterior por symlink")
os.remove(sessions_dir)
os.rename(moved_sessions_dir, sessions_dir)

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
if fail > 0 then print("FAILED CHECKS: " .. table.concat(failed_labels, " | ")) end
os.exit(fail == 0 and 0 or 1)
