package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
-- tests/session_store_traversal_spec.lua
-- Regressão de segurança da Issue #383: path traversal em sessions_history.
-- A defesa vive em session/store/common.lua (safe_filename/jsonl_path) e é
-- herdada por reader/writer/orphan_scan — este spec trava o contrato:
--
--   * IDs válidos continuam resolvendo para SESSIONS_DIR (compatibilidade)
--   * traversal (../, absoluto, \\, null byte, controle) é rejeitado com
--     erro controlado, sem vazar caminhos internos
--   * ':' continua sendo normalizado para '-' no nome de arquivo
--   * reader.read_entries devolve nil + mensagem (não lê nada fora do dir)
local harness = require("tests.helpers.harness")
local common  = require("session.store.common")

local DIR = common.SESSIONS_DIR
local function T(name, ok, detail) harness.T(name, ok, detail) end

harness.sec("IDs legítimos (compatibilidade)")

-- Formato canônico gerado por session/generate.lua: "TUI:main:<6 hex>"
do
  local p = common.jsonl_path("TUI:main:a3f9c2")
  T("ID válido resolve dentro de SESSIONS_DIR", p == DIR .. "/TUI-main-a3f9c2.jsonl", tostring(p))
end

do
  local name, err = common.safe_filename("TUI:main:dead01")
  T("':' normalizado para '-' no filename", name == "TUI-main-dead01" and err == nil, tostring(name))
end

do
  local name = common.safe_filename("TUI:main:aB9xZ7")
  T("hex alfanumérico aceito", name == "TUI-main-aB9xZ7")
end

harness.sec("session_id ausente / vazio usa sessão ativa (contrato da tool)")

do
  local entries, err = require("session.store.reader").read_entries(nil)
  T("nil devolve nil + erro controlado (não quebra)", entries == nil and type(err) == "string", tostring(entries) .. "/" .. tostring(err))
end

harness.sec("Traversal e caminhos perigosos (negativos)")

local attacks = {
  {"../ traversal simples",              "../../etc/passwd"},
  {"múltiplos ../",                      "../../../../../etc/shadow"},
  {"../ no fim",                         "TUI:main:a3f9c2/.."},
  {"caminho absoluto",                   "/etc/passwd"},
  {"barra simples",                      "TUI/main"},
  {"barra invertida",                    "..\\..\\windows\\system32"},
  {"barra invertida simples",            "C:\\tmp\\x"},
  {"null byte",                          "TUI:main:x\0.jsonl"},
  {"byte de controle",                   "TUI:main:x\n"},
  {"ponto-duplo embutido",               "TUI..main"},
  {"id vazio",                           ""},
  {"tipo não-string",                    123},
  {"homoglifo Unicode",                  "TＵI:main:abc"},
}
for _, caso in ipairs(attacks) do
  local path, err = common.jsonl_path(caso[2])
  T("rejeita: " .. caso[1], path == nil and type(err) == "string", tostring(path))
end

do
  -- Erro não vaza caminhos internos nem o payload do atacante.
  local _, err = common.jsonl_path("../../etc/passwd")
  T("mensagem de erro não vaza caminho", not err:find("TermAI") and not err:find("passwd") and not err:find("/"), err or "?")
end

harness.sec("Reader nunca lê fora de SESSIONS_DIR (defesa em profundidade)")

do
  local entries, err = require("session.store.reader").read_entries("../../etc/passwd")
  T("read_entries recusa traversal", entries == nil and type(err) == "string", tostring(entries))
end

do
  local entries, err = require("session.store.reader").read_entries("/etc/passwd")
  T("read_entries recusa caminho absoluto", entries == nil and type(err) == "string", tostring(entries))
end

do
  -- ID válido mas arquivo inexistente: continua devolvendo {} como antes.
  local entries, err = require("session.store.reader").read_entries("TUI:main:zzzzzz")
  T("ID válido inexistente segue devolvendo {}", entries ~= nil and #entries == 0 and err == nil, tostring(err))
end

harness.sec("Writer não grava fora de SESSIONS_DIR")

do
  local w = require("session.store.writer")
  T("append_entry recusa traversal", w.append_entry("../../etc/pwned", {type = "message"}) == false)
  T("write_header recusa traversal", w.write_header("/etc/pwned", "k") == false)
  T("delete_file recusa traversal", w.delete_file("../../etc/passwd") == false)
end

print(("\nPlacar: %d pass / %d fail"):format(harness.pass, harness.fail))
os.exit(harness.fail == 0 and 0 or 1)
