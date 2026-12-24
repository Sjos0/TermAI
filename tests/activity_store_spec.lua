package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

local os_tmp = os.tmpname()
os.remove(os_tmp)
local tmp_dir = os_tmp .. "_act_test"
os.execute('mkdir -p "' .. tmp_dir .. '"')

local common = require("session.store.common")
local orig_dir = common.SESSIONS_DIR
common.SESSIONS_DIR = tmp_dir

local store = require("agent.runtime.activity_store")
local tool_event = require("agent.runtime.tool_event_payload")

-- 1. Persistência e deduplicação por (run_id, tool_call_id)
local ctx = { session_id = "act-s1", run_id = "run-100" }
local tc1 = { id = "tc-1", name = "exec", args = { command = "ls -la", activity = "Listando arquivos", task_title = "Verificando pasta" } }
tool_event.emit(ctx, "tool.call", tc1)
tool_event.emit(ctx, "tool.started", tc1)
tool_event.emit(ctx, "tool.completed", tc1, { status = "succeeded", success = true, elapsedMs = 42 }, "[OK] file.txt")

local list = store.list("act-s1")
assert(#list.tasks == 1, "deve ter 1 tarefa")
assert(list.tasks[1].task_title == "Verificando pasta", "task_title deve ser preservado")
assert(#list.tasks[1].steps == 1, "deduplicação deve manter 1 passo")
local step = list.tasks[1].steps[1]
assert(step.tool == "exec" and step.activity == "Listando arquivos" and step.detail == "ls -la")
assert(step.status == "succeeded" and step.elapsed_ms == 42)

-- 2. Sem frase fixa quando activity/task_title são omitidos
local tc2 = { id = "tc-2", name = "Read", args = { path = "README.md" } }
tool_event.emit(ctx, "tool.completed", tc2, { status = "failed", success = false }, "[FAIL] sem permissão")
list = store.list("act-s1")
assert(#list.tasks[1].steps == 2)
assert(list.tasks[1].steps[2].activity == nil, "não deve inventar frase fixa quando omitida")
assert(list.tasks[1].status == "failed", "tarefa com passo falho deve ficar failed")

-- 3. JSON corrompido não quebra leitura
local bad_path = common.join(common.SESSIONS_DIR, "activities", common.encode_session_id("bad-s") .. ".json")
os.execute('mkdir -p "' .. common.join(common.SESSIONS_DIR, "activities") .. '"')
local bf = io.open(bad_path, "w"); bf:write("{invalid json"); bf:close()
local bad = store.list("bad-s")
assert(type(bad.tasks) == "table" and #bad.tasks == 0, "JSON inválido deve retornar lista vazia")

-- 4. Exclusão de sessão apaga arquivo de atividades
assert(store.delete("act-s1") == true)
assert(#store.list("act-s1").tasks == 0, "atividades devem sumir após delete")

-- 5. Schema expõe activity/task_title opcionais e call_structured remove ambos antes da tool
local tools = { registry = {
  demo = {
    desc = "ferramenta demo",
    schema = { type = "object", required = { "path" }, properties = { path = { type = "string" } } },
    execute = function(a)
      assert(a.activity == nil, "activity não pode chegar na tool")
      assert(a.task_title == nil, "task_title não pode chegar na tool")
      return "[OK] " .. tostring(a.path)
    end,
  },
}}
local function to_set() return {} end
require("lib.tools.schema")(tools, {}, require("json"), to_set)
require("lib.tools.chamada")(tools, {}, require("json"), to_set)
local sch = tools.get_schema()
assert(sch[1]["function"].parameters.properties.activity ~= nil, "schema deve expor activity")
assert(sch[1]["function"].parameters.properties.task_title ~= nil, "schema deve expor task_title")
assert(#tools.registry.demo.schema.required == 1 and tools.registry.demo.schema.properties.activity == nil, "não deve mutar schema original")
local res = tools.call_structured("demo", { path = "a.lua", activity = "Testando", task_title = "Teste" }, { skip_pretool = true })
assert(res == "[OK] a.lua", "tool deve executar normalmente sem campos extras: " .. tostring(res))

common.SESSIONS_DIR = orig_dir
os.execute('rm -rf "' .. tmp_dir .. '"')
print("activity_store_spec: OK")
