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
  check(ok and type(result) == "string" and result:find("Error:", 1, true) == 1,
    label .. " retorna erro controlado")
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
  check(ok and type(result) == "string" and result:find("Error:", 1, true) == 1,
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

local new_text_required = false
for _, field in ipairs(edit_schema.properties.edits.items.required or {}) do
  if field == "new_text" then new_text_required = true end
end
check(new_text_required, "schema continua declarando new_text como obrigatório")

write_content("alpha\nbeta\n")
local line_replace_ok = pcall(edit_handler, {
  path = file_path,
  edits = {{start_line = 2, end_line = 2, new_text = "replacement"}},
})
check(line_replace_ok and read_content() == "alpha\nreplacement\n",
  "Edit por linhas aceita new_text string")

write_content("alpha\nbeta\n")
local line_delete_ok = pcall(edit_handler, {
  path = file_path,
  edits = {{start_line = 2, end_line = 2, new_text = ""}},
})
check(line_delete_ok and read_content() == "alpha\n\n",
  "Edit por linhas aceita string vazia sem remover o separador da linha")

write_content("alpha\nbeta\n")
local exact_replace_ok = pcall(edit_handler, {
  path = file_path,
  edits = {{old_text = "beta", new_text = "replacement"}},
})
check(exact_replace_ok and read_content() == "alpha\nreplacement\n",
  "Edit por old_text aceita new_text string")

write_content("alpha\nbeta\n")
local exact_delete_ok = pcall(edit_handler, {
  path = file_path,
  edits = {{old_text = "beta\n", new_text = ""}},
})
check(exact_delete_ok and read_content() == "alpha\n",
  "Edit por old_text preserva exclusão intencional com string vazia")

os.remove(file_path)
tmp.cleanup()

package.loaded["tools.editor"] = original_editor
package.loaded["tools.memory"] = original_memory

print(string.format("\nISSUE #372: %d/%d checks passed", checks - failures, checks))
os.exit(failures == 0 and 0 or 1)
