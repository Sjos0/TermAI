package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if ok then print("OK:   " .. label)
  else failures = failures + 1; print("FAIL: " .. label) end
end

local tmp = require("tests.helpers.tmp")
local json = require("json")
local common = require("session.store.common")
local original_dir = common.SESSIONS_DIR
local sessions_dir = tmp.dir() .. "/sessions"
os.execute("mkdir -p '" .. sessions_dir .. "'")
common.SESSIONS_DIR = sessions_dir
package.loaded["session.store.index"] = nil
package.loaded["session.store"] = nil

-- P2: falha de diretório/índice interrompe a inicialização; não vira sessão vazia.
local init_session = require("session.manager.parte_1.init")
local manager = {}
local load_calls, orphan_calls = 0, 0
init_session(manager, {
  generate = {},
  store = {
    ensure_dir = function() return false end,
    load_index = function() load_calls = load_calls + 1; return {sessions = {}} end,
  },
  state = {},
  date_utils = {},
  reset_pol = {},
  sess_ops = {},
  orphan = {scan = function() orphan_calls = orphan_calls + 1 end},
})
local init_result, init_error = manager.init({})
check(init_result == nil and type(init_error) == "string",
  "init aborta quando o diretório de sessões não pode ser criado/protegido")
check(load_calls == 0 and orphan_calls == 0,
  "init não carrega nem reconstrói índice após falha do armazenamento")

local manager_bad_index = {}
init_session(manager_bad_index, {
  generate = {},
  store = {
    ensure_dir = function() return true end,
    load_index = function() return nil, "índice ilegível" end,
  },
  state = {},
  date_utils = {},
  reset_pol = {},
  sess_ops = {},
  orphan = {scan = function() orphan_calls = orphan_calls + 1 end},
})
local bad_index_result, bad_index_error = manager_bad_index.init({})
check(bad_index_result == nil and bad_index_error == "índice ilegível",
  "init propaga erro ao carregar índice em vez de iniciar com lista vazia")

-- P2: cada atualização recarrega e modifica o índice sob um lock próprio.
local index = require("session.store.index")
check(index.ensure_dir(), "diretório temporário de sessões disponível")
local first_id, second_id = "TUI:main:index-first", "TUI:main:index-second"
check(index.save_index({active = first_id, sessions = {
  {id = first_id, msg_count = 0, compaction_count = 0, updated_at = "2026-01-01T00:00:00Z"},
}}), "índice inicial criado")
local stale_a = assert(index.load_index())
local stale_b = assert(index.load_index())
check(index.update_session(first_id, function(s) s.msg_count = (s.msg_count or 0) + 1 end),
  "primeiro incremento transacional do contador")
check(index.update_session(first_id, function(s) s.msg_count = (s.msg_count or 0) + 1 end),
  "segundo incremento transacional do contador")
check(index.save_index(stale_a) and index.save_index(stale_b),
  "snapshots antigos podem ser mesclados sem sobrescrever o índice atual")
local merged = assert(index.load_index())
check(merged.sessions[1].msg_count == 2,
  "snapshots desatualizados não perdem incrementos de msg_count")
local child = "lua5.4 -e 'package.path=\"./?.lua;./?/init.lua;./lib/?.lua;\"..package.path; "
  .. "local c=require(\"session.store.common\"); c.SESSIONS_DIR=\"" .. sessions_dir .. "\"; "
  .. "package.loaded[\"session.store.index\"]=nil; "
  .. "local i=require(\"session.store.index\"); "
  .. "assert(i.update_session(\"" .. first_id .. "\", function(s) s.msg_count=(s.msg_count or 0)+1 end))'"
local concurrent_status = os.execute(
  child .. " & p1=$!; " .. child .. " & p2=$!; "
  .. "wait $p1; a=$?; wait $p2; b=$?; test $a -eq 0 -a $b -eq 0")
check(concurrent_status == true or concurrent_status == 0,
  "dois processos Lua atualizam o mesmo índice em paralelo")
merged = assert(index.load_index())
check(merged.sessions[1].msg_count == 4,
  "incrementos simultâneos de processos distintos são somados")
check(index.save_index({sessions = {
  {id = second_id, msg_count = 0, compaction_count = 0, updated_at = "2026-01-02T00:00:00Z"},
}}), "nova sessão adicionada ao índice")
check(index.save_index(stale_a), "snapshot antigo salvo depois da criação de outra sessão")
merged = assert(index.load_index())
local has_first, has_second = false, false
for _, s in ipairs(merged.sessions) do
  if s.id == first_id then has_first = true end
  if s.id == second_id then has_second = true end
end
check(has_first and has_second, "snapshot antigo não apaga sessão criada por outro processo")
check(index.set_active(second_id), "active atualizado sob lock")
check(index.load_index().active == second_id, "active persiste após atualização concorrente")
local stale_before_delete = assert(index.load_index())
check(index.remove_session(second_id), "remoção de sessão e tombstone gravados sob lock")
check(index.save_index(stale_before_delete), "snapshot anterior à exclusão salvo posteriormente")
merged = assert(index.load_index())
local resurrected = false
for _, s in ipairs(merged.sessions) do
  if s.id == second_id then resurrected = true end
end
check(not resurrected and merged.active == first_id,
  "snapshot antigo não ressuscita sessão removida nem restaura active inválido")
local stale_with_count = assert(index.load_index())
check(index.update_session(first_id, function(s) s.msg_count = 0 end),
  "reset do contador executado sob lock")
check(index.save_index(stale_with_count), "snapshot com contador antigo salvo após reset")
check(index.load_index().sessions[1].msg_count == 0,
  "snapshot antigo não desfaz reset de contador")

-- P1: uma mensagem persistida depois do snapshot invalida a compactação antiga.
local writer = require("session.store.writer")
local reader = require("session.store.reader")
local file_lock = require("session.store.file_lock")
local session_id = "TUI:main:stale-compaction"
local transcript_path = assert(common.jsonl_path(session_id))
check(writer.write_header(session_id, "key"), "transcript de teste criado")
check(writer.append_entry(session_id, {
  type = "message", id = "snapshot-message", role = "user", content = "known message",
}), "mensagem pertencente ao snapshot persistida")
local snapshot_ids = { ["snapshot-message"] = true }
local other_lock = file_lock.acquire_shared(transcript_path)
check(other_lock ~= nil, "simulação da segunda instância adquire lock compartilhado")
local concurrent_writer = assert(io.open(transcript_path, "a"))
concurrent_writer:write(json.encode({
  type = "message", id = "late-message", role = "assistant", content = "late concurrent message",
}) .. "\n")
concurrent_writer:close()
other_lock:release()
local compacted, compact_error = writer.rewrite_compacted_session(
  session_id, "key", "summary", 100,
  {{role = "system"}, {role = "user", content = "recent snapshot"}},
  nil, snapshot_ids, nil, "new-compaction")
check(compacted == false and compact_error == "store_changed",
  "compactação obsoleta é cancelada após detectar mensagem externa")
local after = reader.read_active_entries(session_id)
local preserved = false
for _, entry in ipairs(after) do
  if entry.id == "late-message" then preserved = true end
end
check(preserved, "mensagem concorrente permanece no transcript após cancelar compactação")

-- Também rejeita um transcript que perdeu uma mensagem do snapshot, mesmo
-- quando o cabeçalho e o marcador de compactação permanecem iguais.
local missing_id = "TUI:main:missing-snapshot-message"
local missing_path = assert(common.jsonl_path(missing_id))
check(writer.write_header(missing_id, "key"), "transcript para teste de mensagem ausente criado")
check(writer.append_entry(missing_id, {
  type = "message", id = "must-still-exist", role = "user", content = "snapshot message",
}), "mensagem do snapshot gravada para teste de remoção")
local missing_lock = file_lock.acquire_shared(missing_path)
local rewritten = assert(io.open(missing_path, "w"))
rewritten:write(json.encode({type = "session", version = 1, id = missing_id, key = "key"}) .. "\n")
rewritten:close()
missing_lock:release()
local missing_compacted, missing_error = writer.rewrite_compacted_session(
  missing_id, "key", "summary", 100,
  {{role = "system"}, {role = "user", content = "stale snapshot"}},
  nil, { ["must-still-exist"] = true }, nil, "missing-message-compaction")
check(missing_compacted == false and missing_error == "store_changed",
  "compactação obsoleta é cancelada se uma mensagem do snapshot desapareceu")

common.SESSIONS_DIR = original_dir
tmp.cleanup()
print(string.format("\nISSUE #382 REGRESSIONS: %d/%d checks passed", checks - failures, checks))
os.exit(failures == 0 and 0 or 1)
