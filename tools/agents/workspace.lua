-- tools/agents/workspace.lua — Grava os arquivos de identidade de um agente independente.
local json  = require("json")
local paths = require("tools.agents.paths")
local ioh   = require("agent.runtime.agent_identity_io")
local M = {}

local function read_file(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local content = f:read("*a"); f:close(); return content
end

-- Cria o workspace: identity.json (nome + papel), AGENTS.md (funções) e user.json (cópia do orquestrador).
function M.create(id, nome, identidade, funcoes)
  local dir = paths.workspace_abs(id)
  os.execute(string.format("mkdir -p %q", dir))

  local main_dir = paths.root() .. "/workspace"
  ioh.migrate_user_md(main_dir)
  local user_json = read_file(paths.main_user_json())
    or json.encode({ nome = "", como_chamar = "", fuso = "", preferencias = "", notas = "" })
  local identity_json = json.encode({
    nome = nome or id,
    papel = identidade or "",
    tom = "",
    emoji = "",
    avatar = "",
  })

  local ok1 = ioh.atomic_write(dir .. "/identity.json", identity_json)
  local ok2 = ioh.atomic_write(dir .. "/AGENTS.md", (funcoes or "") .. "\n")
  local ok3 = ioh.atomic_write(dir .. "/user.json", user_json)
  if not (ok1 and ok2 and ok3) then
    return false, "falha ao gravar arquivos em " .. dir
  end
  return true, dir
end

-- Remove o workspace inteiro do agente (usado para desfazer uma criação que falhou).
function M.remove(id)
  os.execute(string.format("rm -rf %q", paths.root() .. "/agents/" .. id))
end

return M
