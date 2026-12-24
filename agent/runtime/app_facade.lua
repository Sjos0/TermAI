-- Fachada semântica mínima para o contrato do TermAI Remoto.
local session, models = require("session"), require("models")
local session_store = require("session.store")
local resultado = require("lib.result")
local tool_event = require("agent.runtime.tool_event_payload")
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
  local result, calls_by_id = {}, {}
  for _, item in ipairs(session_store.read_messages(session_id) or {}) do
    local dto = { role = item.role, content = item.content or "", created_at = item.timestamp }
    if item.tool_calls and #item.tool_calls > 0 then
      dto.tool = "call"
      for _, tc in ipairs(item.tool_calls) do
        local name, args = tool_event.parse_tool_call(tc)
        if tc.id then calls_by_id[tc.id] = { name = name, args = args } end
        if not dto.detail and name then
          local d = tool_event.summarize_args(name, args)
          if d ~= "" then dto.detail = d end
        end
      end
    elseif item.tool_call_id then
      local call = calls_by_id[item.tool_call_id]
      dto.tool_call_id, dto.tool = item.tool_call_id, (call and call.name) or item.tool_call_id
      local d = call and tool_event.summarize_args(call.name, call.args) or ""
      if d ~= "" then dto.detail = d end
      dto.content = tool_event.mask_and_truncate(item.content or "")
      dto.output, dto.success = dto.content, resultado.sucesso(item.content or "")
    end
    result[#result + 1] = dto
  end
  return result
end

function M.messages(session_id) return read_messages(session_id) end

function M.activities(session_id)
  if not exists(session_id) then return nil end
  return require("agent.runtime.activity_store").list(session_id)
end

-- Só título e prévia: não processa ferramentas nem relista sessões a cada item.
function M.sessions()
  local result = {}
  for _, item in ipairs(session.list()) do
    local title, last = item.id, nil
    for _, message in ipairs(session_store.read_messages(item.id) or {}) do
      if message.role == "user" and title == item.id then
        local candidate = safe_text(message.content, 80)
        if candidate ~= "" then title = candidate end
      end
      if (message.content or "") ~= "" then last = message end
    end
    local preview = last and last.content or ""
    if last and last.tool_call_id then preview = tool_event.mask_and_truncate(preview) end
    result[#result + 1] = {
      id = item.id, title = title, updated_at = item.last_activity,
      preview = safe_text(preview, 160),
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

return M
