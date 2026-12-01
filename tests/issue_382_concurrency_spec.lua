package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if ok then print("OK:   " .. label)
  else failures = failures + 1; print("FAIL: " .. label) end
end

local tmp = require("tests.helpers.tmp")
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

local init_session = require("session.manager.parte_1.init")
local manager, load_calls, orphan_calls = {}, 0, 0
init_session(manager, {
  generate = {}, store = {
    ensure_dir = function() return false end,
    load_index = function() load_calls = load_calls + 1; return {sessions = {}} end,
  }, state = {}, date_utils = {}, reset_pol = {}, sess_ops = {},
  orphan = {scan = function() orphan_calls = orphan_calls + 1 end},
})
local result, err = manager.init({})
check(result == nil and type(err) == "string", "init aborta quando storage não pode ser criado")
check(load_calls == 0 and orphan_calls == 0, "init não continua com índice vazio após falha")

local index = require("session.store.index")
check(index.ensure_dir(), "diretório de armazenamento disponível")
local first, second = "TUI:main:index-first", "TUI:main:index-second"
check(index.save_index({active = first, sessions = {
  {id = first, msg_count = 0, compaction_count = 0},
}}), "sessão inicial registrada")
local stale_a, stale_b = index.load_index(), index.load_index()
check(index.update_session(first, function(s) s.msg_count = s.msg_count + 1 end), "primeiro incremento registrado")
check(index.update_session(first, function(s) s.msg_count = s.msg_count + 1 end), "segundo incremento registrado")
check(index.save_index(stale_a) and index.save_index(stale_b), "snapshots antigos não sobrescrevem eventos")
check(index.load_index().sessions[1].msg_count == 2, "incrementos sequenciais preservados")
check(index.update_session(first, function(s) s.last_flush_message_id = "flush-anchor" end),
  "cursor de flush é persistido")
check(index.update_session(first, function(s) s.last_flush_message_id = nil end),
  "cursor de flush pode ser removido")
check(index.load_index().sessions[1].last_flush_message_id == nil,
  "remoção de campo é reproduzida pelo journal do índice")

local child = "lua5.4 -e 'package.path=\"./?.lua;./?/init.lua;./lib/?.lua;\"..package.path; "
  .. "local c=require(\"session.store.common\"); c.SESSIONS_DIR=\"" .. sessions_dir .. "\"; "
  .. "local i=require(\"session.store.index\"); assert(i.update_session(\"" .. first
  .. "\", function(s) s.msg_count=(s.msg_count or 0)+1 end))'"
local concurrent = os.execute(child .. " & p1=$!; " .. child
  .. " & p2=$!; wait $p1; a=$?; wait $p2; b=$?; test $a -eq 0 -a $b -eq 0")
check(concurrent == true or concurrent == 0, "dois processos atualizam o índice em paralelo")
check(index.load_index().sessions[1].msg_count == 4, "incrementos concorrentes são somados sem lost update")

check(index.save_index({sessions = {{id = second, msg_count = 0}}}), "segunda sessão registrada")
check(index.set_active(second), "ponteiro ativo atualizado por evento")
local stale_before_delete = index.load_index()
check(index.remove_session(second), "tombstone de exclusão registrado")
check(index.save_index(stale_before_delete), "snapshot anterior pode ser reapresentado sem ressuscitar sessão")
local after_delete = index.load_index()
local resurrected = false
for _, session in ipairs(after_delete.sessions) do if session.id == second then resurrected = true end end
check(not resurrected and after_delete.active == first, "tombstone impede ressurreição e repara active")
for n = 1, 64 do
  check(index.update_session(first, function(s) s.last_activity = "snapshot-" .. n end),
    "evento de índice versionado " .. n)
end
check(#common.list_files(common.index_snapshot_dir()) >= 1, "índice cria snapshots versionados")
local legacy_index = assert(io.open(common.join(sessions_dir, "sessions.json"), "w"))
legacy_index:write(require("json").encode({
  active = first, sessions = {{id = "legacy-index-after-snapshot", msg_count = 7}},
}))
legacy_index:close()
local reconciled_index = assert(index.load_index())
local legacy_index_seen = false
for _, session in ipairs(reconciled_index.sessions) do
  if session.id == "legacy-index-after-snapshot" then legacy_index_seen = true end
end
check(legacy_index_seen, "mudança no índice legado invalida snapshot e entra no replay")
check(#common.list_files(common.index_snapshot_dir()) >= 1,
  "leitura após mudança no índice legado atualiza snapshot")
os.remove(common.join(sessions_dir, "sessions.json"))
local recovered_index = assert(index.load_index())
local recovered_legacy = false
for _, session in ipairs(recovered_index.sessions) do
  if session.id == "legacy-index-after-snapshot" then recovered_legacy = true end
end
check(recovered_legacy, "snapshot mantém dados após remoção da base JSON legada")

local writer = require("session.store.writer")
local reader = require("session.store.reader")
local session_id = "TUI:main:journal-concurrency"
check(writer.write_header(session_id, "key"), "cabeçalho legado-compatible gravado como evento")
check(writer.append_entry(session_id, {
  type = "message", id = "base-message", role = "user", content = "base",
}), "mensagem base gravada no journal")

local child_append = "lua5.4 -e 'package.path=\"./?.lua;./?/init.lua;./lib/?.lua;\"..package.path; "
  .. "local c=require(\"session.store.common\"); c.SESSIONS_DIR=\"" .. sessions_dir .. "\"; "
  .. "local w=require(\"session.store.writer\"); for n=1,20 do assert(w.append_entry(\""
  .. session_id .. "\", {type=\"message\", id=\"worker-\"..n, role=\"assistant\", content=\"parallel\"})) end'"
local parallel_append = os.execute(child_append .. " & p1=$!; " .. child_append
  .. " & p2=$!; wait $p1; a=$?; wait $p2; b=$?; test $a -eq 0 -a $b -eq 0")
check(parallel_append == true or parallel_append == 0, "dois escritores gravam em shards separados")
local entries = reader.read_active_entries(session_id)
local message_count, seen = 0, {}
for _, entry in ipairs(entries) do
  if entry.type == "message" then
    message_count = message_count + 1
    if entry.id then seen[entry.id] = true end
  end
end
check(message_count == 41, "nenhuma mensagem se perde entre processos")
check(seen["worker-1"] and seen["worker-20"] and seen["base-message"], "replay combina todos os shards")
local causal_id = "TUI:main:causal-order"
check(writer.write_header(causal_id, "key"), "sessão de ordem causal criada")
check(writer.append_entry(causal_id, {type = "message", id = "causal-a", role = "user"}), "evento causal inicial gravado")
local causal_script = sessions_dir .. "/causal_child.lua"
local child_file = assert(io.open(causal_script, "w"))
child_file:write(string.format([[
package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local common = require("session.store.common")
common.SESSIONS_DIR = %q
local reader = require("session.store.reader")
reader.read_entries(%q)
local writer = require("session.store.writer")
assert(writer.append_entry(%q, {type="message", id="causal-b", role="assistant"}))
]], sessions_dir, causal_id, causal_id))
child_file:close()
local causal_result = os.execute("lua5.4 " .. causal_script)
check(causal_result == true or causal_result == 0,
  "segundo processo observa o journal antes de responder")
local causal_entries = reader.read_entries(causal_id)
local causal_a, causal_b = 0, 0
for index, entry in ipairs(causal_entries) do
  if entry.id == "causal-a" then causal_a = index end
  if entry.id == "causal-b" then causal_b = index end
end
check(causal_a > 0 and causal_b > causal_a, "Lamport preserva ordem causal entre escritores")

local compacted, compact_error = writer.rewrite_compacted_session(
  session_id, "key", "summary", 100,
  {{role = "system"}, {role = "user", content = "recent"}},
  nil, {["base-message"] = true}, nil, "compaction-1")
check(compacted == true, "compactação é publicada como evento append-only")
entries = reader.read_active_entries(session_id)
local has_summary, has_base, has_recent, after_count = false, false, false, 0
for _, entry in ipairs(entries) do
  if entry.type == "compaction" and entry.id == "compaction-1" then has_summary = true end
  if entry.id == "base-message" then has_base = true end
  if entry.content == "recent" then has_recent = true end
  if entry.type == "message" then after_count = after_count + 1 end
end
check(has_summary and not has_base and has_recent, "snapshot de compactação substitui somente mensagens cobertas")
check(after_count == 41, "mensagens concorrentes não incluídas no snapshot permanecem")
local snapshots = common.list_files(common.session_snapshot_dir(session_id))
check(#snapshots >= 1, "compactação gera snapshot versionado")

local stale_compaction, stale_error = writer.rewrite_compacted_session(
  session_id, "key", "stale", 100, {{role = "system"}, {role = "user", content = "old"}},
  nil, {["worker-1"] = true}, nil, "compaction-stale")
check(stale_compaction == false and stale_error == "store_changed",
  "compactação baseada em versão anterior é rejeitada")

local reset_id = "TUI:main:reset-compaction"
check(writer.write_header(reset_id, "key"), "sessão para teste de reset criada")
check(writer.append_entry(reset_id, {type = "message", id = "will-reset", role = "user"}), "mensagem para reset persistida")
check(writer.delete_file(reset_id), "reset é evento, não exclusão destrutiva")
local missing, missing_error = writer.rewrite_compacted_session(
  reset_id, "key", "stale", 10, {{role = "system"}, {role = "user"}},
  nil, {["will-reset"] = true}, nil, "missing-compaction")
check(missing == false and missing_error == "store_changed", "snapshot que referencia mensagem removida é rejeitado")

local periodic_id = "TUI:main:periodic-snapshot"
check(writer.write_header(periodic_id, "key"), "sessão para snapshot periódico criada")
for n = 1, 63 do
  check(writer.append_entry(periodic_id, {type = "message", id = "periodic-" .. n, role = "user"}), "append de journal " .. n)
end
check(#common.list_files(common.session_snapshot_dir(periodic_id)) >= 1,
  "journal cria snapshot versionado periodicamente")
local original_popen, original_execute = io.popen, os.execute
local external_calls = 0
io.popen = function(...)
  external_calls = external_calls + 1
  return original_popen(...)
end
os.execute = function(...)
  external_calls = external_calls + 1
  return original_execute(...)
end
assert(writer.append_entry("TUI:main:hotpath", {
  type = "message", id = "hotpath-1", role = "user",
}))
local first_append_calls = external_calls
for n = 2, 26 do
  assert(writer.append_entry("TUI:main:hotpath", {
    type = "message", id = "hotpath-" .. n, role = "user",
  }))
end
io.popen, os.execute = original_popen, original_execute
check(first_append_calls > 0,
  "primeiro append valida o caminho de armazenamento")
check(external_calls == first_append_calls,
  "25 appends seguintes não iniciam subprocessos de validação por mensagem")
local snapshots_before_checkpoint = #common.list_files(common.session_snapshot_dir(periodic_id))
for n = 1, 64 do
  assert(writer.append_entry(periodic_id, {
    type = "message", id = "after-checkpoint-" .. n, role = "user",
  }))
end
check(#common.list_files(common.session_snapshot_dir(periodic_id)) > snapshots_before_checkpoint,
  "journal publica novo snapshot após 64 eventos posteriores ao checkpoint")
local snapshots_before_legacy_change = #common.list_files(common.session_snapshot_dir(periodic_id))
assert(writer.append_entry(periodic_id, {
  type = "message", id = "post-checkpoint-one", role = "user",
}))
local periodic_legacy = assert(common.jsonl_path(periodic_id))
local legacy_append = assert(io.open(periodic_legacy, "a"))
legacy_append:write(require("json").encode({
  type = "message", id = "external-legacy", role = "user", content = "external",
}) .. "\n")
legacy_append:close()
local external_seen = false
for _, entry in ipairs(reader.read_entries(periodic_id)) do
  if entry.id == "external-legacy" then external_seen = true end
end
check(external_seen, "alteração externa no JSONL invalida snapshot e é incorporada")
reader.read_entries(periodic_id)
check(#common.list_files(common.session_snapshot_dir(periodic_id)) > snapshots_before_legacy_change,
  "mudança legacy atualiza snapshot mesmo com menos de 64 eventos novos")
os.remove(periodic_legacy)
local recovered_external = false
for _, entry in ipairs(reader.read_entries(periodic_id)) do
  if entry.id == "external-legacy" then recovered_external = true end
end
check(recovered_external, "snapshot válido recupera transcript se base legacy desaparecer")
local listed_ids = require("session.store.writer").list_transcript_files()
local exact_id = false
for _, id in ipairs(listed_ids) do if id == session_id then exact_id = true end end
check(exact_id, "listagem de shards preserva IDs com hífen sem colisão")

local flush_cursor = require("agent.main_loop.flush_cursor")
local ctx = {msgs = {{role = "system"}, {role = "user", _session_entry_id = "anchor"}, {role = "assistant"}}}
local anchor = flush_cursor.capture(ctx, 3)
local rebased = flush_cursor.rebase({msgs = {{role = "system"}, {role = "system"}, {role = "user", _session_entry_id = "anchor"}}}, anchor)
check(rebased == 4, "cursor de flush é rebaseado pela identidade da mensagem")
check(flush_cursor.rebase({msgs = {{role = "system"}}}, anchor) == 2,
  "âncora removida causa reprocessamento seguro, sem pular mensagens")

local old_state, old_dates, old_ops, old_generate, old_store =
  package.loaded["session.manager.state"], package.loaded["session.manager.date_utils"],
  package.loaded["session.manager.session_ops"], package.loaded["session.generate"],
  package.loaded["session.store"]
package.loaded["session.manager.state"] = {_current = "mock"}
package.loaded["session.manager.date_utils"] = {now_iso = function() return "2026-11-30T00:00:00Z" end}
package.loaded["session.manager.session_ops"] = {find_session = function() return nil end}
package.loaded["session.generate"] = {entry_id = function() return "entry-mock" end}
package.loaded["session.store"] = {
  append_message = function() return true end,
  update_session = function() return false, "index unavailable" end,
}
package.loaded["session.manager.messages.save_message"] = nil
local save_message = require("session.manager.messages.save_message")
local old_write = io.write
io.write = function() end
local saved, saved_id = save_message("assistant", "durable", 1, false, nil, nil, nil, nil, false, {})
io.write = old_write
check(saved == true and saved_id == "entry-mock", "falha do índice não desfaz mensagem já persistida")
package.loaded["session.manager.state"], package.loaded["session.manager.date_utils"] = old_state, old_dates
package.loaded["session.manager.session_ops"], package.loaded["session.generate"] = old_ops, old_generate
package.loaded["session.store"] = old_store
package.loaded["session.manager.messages.save_message"] = nil

local install = assert(io.open("install.sh", "r"))
local install_text = install:read("*a"); install:close()
check(not install_text:find("util-linux", 1, true), "instalador não exige util-linux")
check(not install_text:find("flock", 1, true), "persistência não exige flock")

require("session.store.writer.append_cache").close()
common.SESSIONS_DIR = original_dir
tmp.cleanup()
print(string.format("\nISSUE #382 JOURNAL: %d/%d checks passed", checks - failures, checks))
os.exit(failures == 0 and 0 or 1)
