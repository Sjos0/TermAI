-- agent_identity.lua — API de leitura/escrita segura de identity.json, user.json, SOUL.md e AGENTS.md.
local json = require("json")
local paths = require("tools.agents.paths")
local ioh = require("agent.runtime.agent_identity_io")
local M = {}

M.ALLOWED_FILES = {
  ["identity.json"] = true,
  ["user.json"] = true,
  ["SOUL.md"] = true,
  ["AGENTS.md"] = true,
}

M.revision = ioh.revision
M.atomic_write = ioh.atomic_write
M.validate_identity = ioh.validate_identity
M.validate_user = ioh.validate_user
M.format_prompt_block = ioh.format_prompt_block
M.migrate_identity_md = ioh.migrate_identity_md
M.migrate_user_md = ioh.migrate_user_md

function M.is_allowed_file(name)
  return type(name) == "string" and M.ALLOWED_FILES[name] == true
end

local function load_cfg(cfg)
  if type(cfg) == "table" then return cfg end
  local ok, mod = pcall(require, "config")
  if ok and mod and mod.load then return mod.load() or {} end
  return {}
end

function M.list_agents(cfg)
  cfg = load_cfg(cfg)
  local root = paths.root()
  local out = {
    { id = "main", name = "TermAI", workspace_rel = "workspace", workspace_abs = root .. "/workspace" },
  }
  local list = cfg and cfg.agents and cfg.agents.list or {}
  for _, entry in ipairs(list) do
    if type(entry) == "table" and type(entry.id) == "string" and entry.id ~= "main" then
      local rel = entry.workspace or paths.workspace_rel(entry.id)
      out[#out + 1] = { id = entry.id, name = entry.name or entry.id, workspace_rel = rel, workspace_abs = root .. "/" .. rel }
    end
  end
  return out
end

function M.resolve_agent(id, cfg)
  if type(id) ~= "string" or id == "" then return nil end
  for _, a in ipairs(M.list_agents(cfg)) do
    if a.id == id then return a end
  end
  return nil
end

function M.read_file(agent_id, filename, cfg)
  if not M.is_allowed_file(filename) then return nil, { code = "invalid_file" } end
  local agent = M.resolve_agent(agent_id, cfg)
  if not agent then return nil, { code = "agent_not_found" } end
  if filename == "identity.json" then ioh.migrate_identity_md(agent.workspace_abs)
  elseif filename == "user.json" then ioh.migrate_user_md(agent.workspace_abs) end
  local content = ioh.read_raw(agent.workspace_abs .. "/" .. filename) or ""
  return { agent_id = agent.id, file = filename, content = content, revision = ioh.revision(content) }
end

function M.write_file(agent_id, filename, content, expected_rev, cfg)
  if not M.is_allowed_file(filename) then return nil, { code = "invalid_file" } end
  local agent = M.resolve_agent(agent_id, cfg)
  if not agent then return nil, { code = "agent_not_found" } end
  if type(content) ~= "string" then return nil, { code = "invalid_content" } end
  local cur = M.read_file(agent_id, filename, cfg)
  if expected_rev ~= nil and expected_rev ~= "" and expected_rev ~= cur.revision then
    return nil, { code = "revision_conflict", current_revision = cur.revision, current_content = cur.content }
  end
  local final = content
  if filename == "identity.json" or filename == "user.json" then
    local ok, decoded = pcall(json.decode, content)
    if not ok or type(decoded) ~= "table" then return nil, { code = "invalid_json" } end
    local validator = filename == "identity.json" and ioh.validate_identity or ioh.validate_user
    local clean, verr = validator(decoded)
    if not clean then return nil, { code = verr } end
    final = json.encode(clean)
  end
  os.execute(string.format("mkdir -p %q", agent.workspace_abs))
  local wok, werr = ioh.atomic_write(agent.workspace_abs .. "/" .. filename, final)
  if not wok then return nil, { code = "write_failed", message = werr } end
  return { agent_id = agent.id, file = filename, content = final, revision = ioh.revision(final) }
end

return M
