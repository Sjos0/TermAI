-- tests/agent_identity_spec.lua — Testes de migração, validação, revisão e whitelist (Fase 3).
package.path = "./?.lua;./lib/?.lua;./agent/?.lua;" .. package.path
local json = require("json")
local paths = require("tools.agents.paths")
local identity = require("agent.runtime.agent_identity")
local ioh = require("agent.runtime.agent_identity_io")

local tmp = os.tmpname()
os.remove(tmp)
os.execute(string.format("mkdir -p %q/workspace %q/agents/coder/workspace", tmp, tmp))
paths.base_override = tmp

local cfg = {
  agents = {
    list = {
      { id = "coder", name = "Coder", workspace = "agents/coder/workspace" },
    },
  },
}

local function write_raw(path, content)
  local f = assert(io.open(path, "w")); f:write(content); f:close()
end

-- 1. Lista main + agentes independentes
local agents = identity.list_agents(cfg)
assert(#agents == 2 and agents[1].id == "main" and agents[2].id == "coder", "list_agents mismatch")

-- 2. Migração IDENTITY.md -> identity.json com backup .bak
write_raw(tmp .. "/workspace/IDENTITY.md", "# TermAI Principal\nAssistente útil e direto.\n")
local id_res, id_err = identity.read_file("main", "identity.json", cfg)
assert(id_res and not id_err, "read identity.json failed")
local id_obj = json.decode(id_res.content)
assert(id_obj.nome == "TermAI Principal", "expected nome from heading")
assert(id_obj.papel:find("Assistente útil", 1, true), "expected papel preserved")
assert(ioh.file_exists(tmp .. "/workspace/IDENTITY.md.bak"), "IDENTITY.md.bak missing")

-- 3. Migração USER.md -> user.json preservando texto não mapeado em notas
write_raw(tmp .. "/workspace/USER.md", "Nome: Samuca\nComo chamar: FX\nFuso: America/Belem\nObservação livre que não pode sumir.\n")
local u_res = assert(identity.read_file("main", "user.json", cfg))
local u_obj = json.decode(u_res.content)
assert(u_obj.nome == "Samuca" and u_obj.como_chamar == "FX" and u_obj.fuso == "America/Belem")
assert(u_obj.notas:find("Observação livre que não pode sumir.", 1, true), "unmapped text lost!")
assert(ioh.file_exists(tmp .. "/workspace/USER.md.bak"), "USER.md.bak missing")

-- 4. Whitelist bloqueia path traversal e arquivos fora da lista
local bad1, err1 = identity.read_file("main", "../config.json", cfg)
assert(not bad1 and err1.code == "invalid_file")
local bad2, err2 = identity.write_file("main", "MEMORY.md", "x", nil, cfg)
assert(not bad2 and err2.code == "invalid_file")

-- 5. JSON inválido e schema inválido rejeitados
local bad3, err3 = identity.write_file("coder", "identity.json", "{quebrado", nil, cfg)
assert(not bad3 and err3.code == "invalid_json")
local bad4, err4 = identity.write_file("coder", "identity.json", json.encode({ nome = 123 }), nil, cfg)
assert(not bad4 and err4.code == "invalid_schema")

-- 6. Escrita válida + conflito de revisão
local w1 = assert(identity.write_file("coder", "identity.json",
  json.encode({ nome = "Coder", papel = "Dev", tom = "direto", emoji = "💻", avatar = "" }), nil, cfg))
assert(w1.revision and #w1.revision == 16)
local conflict, cerr = identity.write_file("coder", "identity.json",
  json.encode({ nome = "Outro", papel = "X", tom = "", emoji = "", avatar = "" }), "0000000000000000", cfg)
assert(not conflict and cerr.code == "revision_conflict" and cerr.current_revision == w1.revision)

-- 7. SOUL.md e AGENTS.md em texto livre
local soul = assert(identity.write_file("coder", "SOUL.md", "Seja objetivo.", nil, cfg))
assert(soul.content == "Seja objetivo.")
assert(identity.read_file("coder", "SOUL.md", cfg).content == "Seja objetivo.")

-- 8. Formatação do prompt usa identity.json e user.json
local block_id = identity.format_prompt_block(tmp .. "/agents/coder/workspace", "identity")
assert(block_id:find("Coder", 1, true) and block_id:find("Dev", 1, true))
local block_u = identity.format_prompt_block(tmp .. "/workspace", "user")
assert(block_u:find("Samuca", 1, true) and block_u:find("Observação livre", 1, true))

os.execute(string.format("rm -rf %q", tmp))
print("agent_identity_spec: OK")
