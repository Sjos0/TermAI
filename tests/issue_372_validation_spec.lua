package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

local failures = 0
local checks = 0

local function check(condition, message)
  checks = checks + 1
  if condition then
    print("OK:   " .. message)
    return
  end
  failures = failures + 1
  print("FAIL: " .. message)
end

local original_session = package.loaded.session
local original_store = package.loaded["session.store"]
local session_calls = {}
local registered_sessions = {}

package.loaded.session = {
  current = function()
    return "active-session"
  end,
}

package.loaded["session.store"] = {
  read_entries = function(session_id)
    session_calls[#session_calls + 1] = session_id
    return {
      {type = "message", role = "user", content = "history"},
    }
  end,
}

require("tools.sessions").register({
  register = function(name, description, handler, schema)
    registered_sessions[name] = {
      handler = handler,
      schema = schema,
    }
  end,
})

local sessions_history = registered_sessions.sessions_history.handler

local function expect_active(arg, label)
  session_calls = {}
  local ok, result = pcall(sessions_history, arg)
  check(ok, label .. " não lança exceção")
  check(session_calls[1] == "active-session", label .. " usa a sessão ativa")
  if ok then
    check(result:find("Histórico da sessão active-session", 1, true) ~= nil,
      label .. " retorna o histórico da sessão ativa")
  end
end

local function expect_session_error(arg, label)
  session_calls = {}
  local ok, result = pcall(sessions_history, arg)
  check(ok and type(result) == "string" and result:find("[FAIL]", 1, true) == 1,
    label .. " retorna falha reconhecida pelo protocolo do Harness")
  check(not require("lib.result").sucesso(result), label .. " é classificado como falha")
  check(#session_calls == 0, label .. " não encaminha ID inválido ao store")
end

expect_active(nil, "sessions_history(nil)")
expect_active({}, "sessions_history({})")
expect_active("", "sessions_history(string vazia)")
expect_active({session_id = ""}, "session_id vazio")
expect_active({other_option = true}, "tabela com opção não relacionada")
expect_session_error(false, "sessions_history(false)")
expect_session_error(42, "sessions_history(42)")
expect_session_error({session_id = false}, "session_id=false")
expect_session_error({session_id = 42}, "session_id numérico")
expect_session_error({session_id = {}}, "session_id tabela")
expect_session_error({session_id = "../outside"}, "session_id com traversal")
expect_session_error({session_id = "../../../../../../tmp/probe"}, "session_id com traversal profundo")
expect_session_error({session_id = "/tmp/probe"}, "session_id absoluto")
expect_session_error({session_id = "..\\outside"}, "session_id com barra invertida")

session_calls = {}
local valid_scalar_ok, valid_scalar_result = pcall(sessions_history, "past-session")
check(valid_scalar_ok and session_calls[1] == "past-session",
  "ID string legado é encaminhado ao store")
check(valid_scalar_ok and valid_scalar_result:find("Histórico da sessão past-session", 1, true) ~= nil,
  "ID string legado retorna o histórico solicitado")

session_calls = {}
local valid_table_ok, valid_table_result = pcall(sessions_history, {session_id = "past-session"})
check(valid_table_ok and session_calls[1] == "past-session",
  "session_id string estruturado é encaminhado ao store")
check(valid_table_ok and valid_table_result:find("Histórico da sessão past-session", 1, true) ~= nil,
  "session_id estruturado retorna o histórico solicitado")

package.loaded.session = original_session
package.loaded["session.store"] = original_store

local original_editor = package.loaded["tools.editor"]
local original_memory = package.loaded["tools.memory"]

package.loaded["tools.memory"] = {
  invalidate_cache = function() end,
}
package.loaded["tools.editor"] = nil

local editor = require("tools.editor")
local registered_editor = {}
editor.register_tools({
  register = function(name, description, handler, schema)
    registered_editor[name] = {
      handler = handler,
      schema = schema,
    }
  end,
}, {
  expand_path = function(path)
    return path
  end,
  file_info = function(content)
    return string.format("size=%d", #content)
  end,
  luac_validate = function()
    return nil
  end,
})

local edit_handler = registered_editor.Edit.handler
local edit_schema = registered_editor.Edit.schema
local tmp = require("tests.helpers.tmp")
local file_path = tmp.name("issue_372") .. ".txt"

local function write_content(content)
  local file = assert(io.open(file_path, "w"))
  file:write(content)
  file:close()
end

local function read_content()
  local file = assert(io.open(file_path, "r"))
  local content = file:read("*a")
  file:close()
  return content
end

local function expect_edit_rejected(edit, label)
  write_content("alpha\nbeta\n")
  local before = read_content()
  local ok, result = pcall(edit_handler, {
    path = file_path,
    edits = {edit},
  })
  check(ok and type(result) == "string" and result:find("[FAIL]", 1, true) == 1,
    label .. " retorna erro controlado")
  check(read_content() == before, label .. " não modifica o arquivo")
end

expect_edit_rejected(
  {start_line = 2},
  "Edit por linhas sem new_text"
)
expect_edit_rejected(
  {start_line = 2, new_text = 123},
  "Edit por linhas com new_text numérico"
)
expect_edit_rejected(
  {start_line = 2, new_text = false},
  "Edit por linhas com new_text booleano"
)
expect_edit_rejected(
  {start_line = 2, newText = "replacement"},
  "Edit por linhas com alias camelCase"
)
expect_edit_rejected(
  {old_text = "beta"},
  "Edit por old_text sem new_text"
)
expect_edit_rejected(
  {old_text = "beta", new_text = {}},
  "Edit por old_text com new_text tabela"
)
expect_edit_rejected(
  {old_text = 42, new_text = "replacement"},
  "Edit por old_text numérico"
)
expect_edit_rejected(
  {old_text = false, new_text = "replacement"},
  "Edit por old_text booleano"
)
expect_edit_rejected(
  {start_line = "2", new_text = "replacement"},
  "Edit por start_line string"
)
expect_edit_rejected(
  {start_line = 2, end_line = "2", new_text = "replacement"},
  "Edit por end_line string"
)
expect_edit_rejected(
  {start_line = 2, end_line = false, new_text = "replacement"},
  "Edit por end_line booleano"
)
expect_edit_rejected(
  {start_line = 1.5, new_text = "replacement"},
  "Edit por start_line fracionário"
)
expect_edit_rejected(
  {start_line = 2, end_line = 1, new_text = "replacement"},
  "Edit por end_line anterior ao start_line"
)
expect_edit_rejected(
  {end_line = 2, new_text = "replacement"},
  "Edit por end_line sem start_line"
)
expect_edit_rejected(
  {start_line = 2, old_text = "beta", new_text = "replacement"},
  "Edit com seletores old_text e start_line conflitantes"
)

local new_text_required = false
for _, field in ipairs(edit_schema.properties.edits.items.required or {}) do
  if field == "new_text" then new_text_required = true end
end
check(new_text_required, "schema continua declarando new_text como obrigatório")

write_content("alpha\nbeta\n")
local line_replace_ok, line_replace_result = pcall(edit_handler, {
  path = file_path,
  edits = {{start_line = 2, end_line = 2, new_text = "replacement"}},
})
check(line_replace_ok and require("lib.result").sucesso(line_replace_result)
    and read_content() == "alpha\nreplacement\n",
  "Edit por linhas aceita new_text string")

write_content("alpha\nbeta\n")
local line_delete_ok, line_delete_result = pcall(edit_handler, {
  path = file_path,
  edits = {{start_line = 2, end_line = 2, new_text = ""}},
})
check(line_delete_ok and require("lib.result").sucesso(line_delete_result)
    and read_content() == "alpha\n\n",
  "Edit por linhas aceita string vazia sem remover o separador da linha")

write_content("alpha\nbeta\n")
local exact_replace_ok, exact_replace_result = pcall(edit_handler, {
  path = file_path,
  edits = {{old_text = "beta", new_text = "replacement"}},
})
check(exact_replace_ok and require("lib.result").sucesso(exact_replace_result)
    and read_content() == "alpha\nreplacement\n",
  "Edit por old_text aceita new_text string")

write_content("alpha\nbeta\n")
local exact_delete_ok, exact_delete_result = pcall(edit_handler, {
  path = file_path,
  edits = {{old_text = "beta\n", new_text = ""}},
})
check(exact_delete_ok and require("lib.result").sucesso(exact_delete_result)
    and read_content() == "alpha\n",
  "Edit por old_text preserva exclusão intencional com string vazia")


-- JSON null no meio da lista não pode fazer o handler aplicar só o prefixo.
write_content("alpha\nbeta\n")
local sparse_before = read_content()
local json = require("json")
local sparse_raw = '{"path":' .. json.encode(file_path)
  .. ',"edits":[{"old_text":"alpha","new_text":"first"},null,'
  .. '{"old_text":"beta","new_text":"second"}]}'
local sparse_args = require("agent.api.request_stream.tool_parser").parse({
  {id = "sparse-edit", name = "Edit", arguments = sparse_raw},
})[1].args
local sparse_ok, sparse_result = pcall(edit_handler, sparse_args)
check(sparse_ok and type(sparse_result) == "string"
    and sparse_result:find("[FAIL]", 1, true) == 1,
  "Edit rejeita lista JSON com null entre alterações")
check(read_content() == sparse_before,
  "Edit com lista esparsa não aplica nenhuma alteração")

write_content("alpha\nbeta\n")
local trailing_before = read_content()
local trailing_raw = '{"path":' .. json.encode(file_path)
  .. ',"edits":[{"old_text":"alpha","new_text":"first"},null]}'
local trailing_args = require("agent.api.request_stream.tool_parser").parse({
  {id = "trailing-edit", name = "Edit", arguments = trailing_raw},
})[1].args
local trailing_ok, trailing_result = pcall(edit_handler, trailing_args)
check(trailing_ok and type(trailing_result) == "string"
    and trailing_result:find("[FAIL]", 1, true) == 1,
  "Edit rejeita null no fim da lista")
check(read_content() == trailing_before,
  "Edit com null final não aplica alterações parciais")

-- A fronteira call_structured -> lib.result -> tracker precisa preservar o status
-- de falha usado pelo executor nativo do Harness.
local original_hooks = package.loaded["agent.hooks.engine"]
package.loaded["agent.hooks.engine"] = {
  run = function() return true end,
}
local tools_mod = {registry = {}}
tools_mod.registry.Edit = {execute = edit_handler, schema = edit_schema}
require("tools.chamada")(tools_mod, {}, require("json"), function() return {} end)
local result_helper = require("lib.result")
local tracker = require("agent.loop.tool_runner.tracker")

write_content("alpha\nbeta\n")
local invalid_args = {path = file_path, edits = {{old_text = 42, new_text = "replacement"}}}
local invalid_result = tools_mod.call_structured("Edit", invalid_args, {skip_pretool = true})
local invalid_success = result_helper.sucesso(invalid_result)
local invalid_ctx = {}
tracker.track_file(invalid_ctx, "Edit", invalid_args, invalid_success)
check(not invalid_success, "call_structured classifica Edit inválido como falha")
check(invalid_ctx.session_files == nil or not (invalid_ctx.session_files.edited
    and invalid_ctx.session_files.edited.set[file_path]),
  "Edit inválido não entra no tracker nem em <edited_files>")
check(read_content() == "alpha\nbeta\n", "Edit inválido via call_structured preserva o arquivo")

write_content("alpha\nbeta\n")
local valid_args = {path = file_path, edits = {{old_text = "beta", new_text = "replacement"}}}
local valid_result = tools_mod.call_structured("Edit", valid_args, {skip_pretool = true})
local valid_success = result_helper.sucesso(valid_result)
local valid_ctx = {}
tracker.track_file(valid_ctx, "Edit", valid_args, valid_success)
check(valid_success and valid_ctx.session_files.edited.set[file_path],
  "Edit válido continua como sucesso e entra no tracker")

write_content("alpha\nbeta\n")
local delete_args = {path = file_path, edits = {{old_text = "beta\n", new_text = ""}}}
local delete_result = tools_mod.call_structured("Edit", delete_args, {skip_pretool = true})
check(result_helper.sucesso(delete_result) and read_content() == "alpha\n",
  "exclusão explícita com new_text vazio continua como sucesso")
package.loaded["agent.hooks.engine"] = original_hooks

os.remove(file_path)
tmp.cleanup()

package.loaded["tools.editor"] = original_editor
package.loaded["tools.memory"] = original_memory

print(string.format("\nISSUE #372: %d/%d checks passed", checks - failures, checks))
os.exit(failures == 0 and 0 or 1)
