-- Fachada semântica mínima para o contrato do TermAI Remoto.
local session, models = require("session"), require("models")
local session_store = require("session.store")
local M = {}

local function safe_text(value, limit)
  local text = tostring(value or ""):gsub("[%c]", " "):gsub("%s+", " ")
  text = text:match("^%s*(.-)%s*$") or ""
  return #text > limit and text:sub(1, limit) or text
end

local function exists(session_id)
  for _, item in ipairs(session.list()) do
    if item.id == session_id then return true end
  end
  return false
end

local function read_messages(session_id)
  if not exists(session_id) then return nil end
  local result = {}
  for _, item in ipairs(session_store.read_messages(session_id) or {}) do
    local dto = { role = item.role, content = item.content or "", created_at = item.timestamp }
    if item.tool_call_id then dto.tool = item.tool_call_id
    elseif item.tool_calls and #item.tool_calls > 0 then dto.tool = "call" end
    result[#result + 1] = dto
  end
  return result
end

function M.messages(session_id) return read_messages(session_id) end

function M.sessions()
  local result = {}
  for _, item in ipairs(session.list()) do
    local history = read_messages(item.id) or {}
    local title, preview = item.id, ""
    for _, message in ipairs(history) do
      if message.role == "user" and title == item.id then
        local candidate = safe_text(message.content, 80)
        if candidate ~= "" then title = candidate end
      end
      if message.content ~= "" then preview = safe_text(message.content, 160) end
    end
    result[#result + 1] = {
      id = item.id, title = title, updated_at = item.last_activity, preview = preview,
    }
  end
  return result
end

local function activate_context(ctx, session_id, history)
  local prompt = require("prompt")
  ctx.msgs = {{ role = "system", content = prompt.build(
    ctx.workspace, require("tools"), session_id, ctx.cfg) }}
  for _, message in ipairs(history or {}) do ctx.msgs[#ctx.msgs + 1] = message end
  ctx.session_id = session_id
  ctx.tokens = session.load_session_tokens() or 0
  local status, ref = session.status(), models.get_active()
  ref = status and status.model or ref
  local active = ref and models.resolve(ref)
  if active then ctx.active = active end
end

function M.create_session(ctx)
  local id = session.new()
  if not id then return nil, { code = "session_create_failed" } end
  activate_context(ctx, id, {})
  local ref = models.get_active()
  if ref then session.set_model(ref) end
  return id
end

function M.select_session(ctx, session_id)
  if not exists(session_id) then return nil, { code = "session_not_found" } end
  local history = session.switch(session_id)
  if not history then return nil, { code = "session_switch_failed" } end
  activate_context(ctx, session_id, history)
  return true
end

function M.model_catalog()
  local groups, providers, active = {}, {}, models.get_active()
  for _, provider in ipairs(models.list_providers()) do
    groups[provider.id] = { name = provider.id, models = {} }
    providers[#providers + 1] = provider.id
  end
  table.sort(providers)
  for _, item in ipairs(models.list()) do
    local group = groups[item.provider]
    if group then
      group.models[#group.models + 1] = { id = item.id, primary = item.ref == active }
    end
  end
  local result = {}
  for _, name in ipairs(providers) do
    table.sort(groups[name].models, function(a, b) return a.id < b.id end)
    result[#result + 1] = groups[name]
  end
  return { providers = result }
end

function M.set_primary(ctx, provider, model)
  if type(provider) ~= "string" or type(model) ~= "string"
      or provider == "" or model == "" or provider:find("[/%c]") or model:find("[%c]") then
    return nil, { code = "invalid_model_reference" }
  end
  local ref, previous = provider .. "/" .. model, models.get_active()
  local resolved = models.resolve(ref)
  if not resolved then return nil, { code = "model_not_found" } end
  if not models.set_active(ref) then return nil, { code = "model_persist_failed" } end
  local ok, saved = pcall(require("config").set, "agents.defaults.model.primary", ref)
  if not ok or saved == false then
    if previous then models.set_active(previous) end
    return nil, { code = "model_config_persist_failed" }
  end
  session.set_model(ref)
  ctx.active, ctx.cfg = resolved, require("config").load()
  return { provider = provider, model = model, primary = true }
end

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/agent/runtime/app_facade.lua$") or "."
local file = io.open(root .. "/VERSION", "r")
M.version = file and (file:read("*l") or "unknown") or "unknown"
if file then file:close() end

return M
