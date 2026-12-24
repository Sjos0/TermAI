-- agent/runtime/tool_event_payload.lua — Enriquece eventos e histórico de tools com argumentos mascarados.
local events = require("agent.runtime.events")
local secret_mask = require("agent.runtime.secret_mask")
local M = {}

local MAX_DETAIL_BYTES = 500
local MAX_OUTPUT_BYTES = 2000
local MAX_LABEL_BYTES = 120

local function normalize_line(s)
  return tostring(s or ""):gsub("[\r\n]+", " "):match("^%s*(.-)%s*$") or ""
end

local function extract_raw_summary(name, args)
  if type(args) == "string" then
    return args
  end
  if type(args) ~= "table" then
    return ""
  end
  if name == "Grep" or name == "grep" then
    return string.format('"%s" in %s', args.pattern or "", args.path or ".")
  end
  if (name == "Read" or name == "read") and args.start_line then
    return string.format("%s:%s-%s", args.path or "", args.start_line, args.end_line or args.start_line)
  end
  local primary = args.command or args.cmd or args.path or args.file
    or args.query or args.url or args.pattern or args.expression
    or args.name or args.arg or args.task or args.session_id
  if type(primary) == "string" and primary ~= "" then
    return primary
  end
  for k, v in pairs(args) do
    if k ~= "activity" and k ~= "task_title" and type(v) == "string" and v ~= "" then
      return v
    end
  end
  return ""
end

local function sanitize_label(value)
  if type(value) ~= "string" then return nil end
  local line = normalize_line(value)
  if line == "" then return nil end
  return secret_mask.mask_and_truncate(line, MAX_LABEL_BYTES, " … [truncado]")
end

function M.parse_tool_call(tc)
  local name = tc.name or (tc["function"] and tc["function"].name)
  local args = tc.args or (tc["function"] and tc["function"].arguments)
  if type(args) == "string" and args:sub(1, 1) == "{" then
    local ok, decoded = pcall(require("json").decode, args)
    if ok and type(decoded) == "table" then args = decoded end
  end
  return name, args
end

function M.summarize_args(name, args)
  local raw = normalize_line(extract_raw_summary(name, args))
  if raw == "" then return "" end
  -- Sempre mascara ANTES de cortar em 500 bytes (UTF-8 seguro).
  return secret_mask.mask_and_truncate(raw, MAX_DETAIL_BYTES, " … [truncado]")
end

function M.mask_and_truncate(value, max_bytes)
  return secret_mask.mask_and_truncate(value, max_bytes or MAX_OUTPUT_BYTES)
end

function M.build_payload(tc, fields, result)
  local payload = {}
  for k, v in pairs(fields or {}) do
    payload[k] = v
  end
  local name, args = M.parse_tool_call(tc or {})
  payload.toolCallId = tc and tc.id or nil
  payload.toolName = name
  local detail = M.summarize_args(name, args)
  if detail ~= "" then
    payload.detail = detail
  end
  if type(args) == "table" then
    payload.activity = sanitize_label(args.activity)
    payload.taskTitle = sanitize_label(args.task_title)
  end
  if result ~= nil then
    payload.output = M.mask_and_truncate(result, MAX_OUTPUT_BYTES)
  end
  return payload
end

function M.emit(ctx, event_type, tc, fields, result)
  if not ctx or not ctx.run_id then return end
  local payload = M.build_payload(tc, fields, result)
  events.publish(event_type, ctx.session_id, ctx.run_id, payload)
  pcall(function()
    require("agent.runtime.activity_store").record_event(ctx.session_id, ctx.run_id, event_type, payload)
  end)
end

return M
