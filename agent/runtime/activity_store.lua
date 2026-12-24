-- agent/runtime/activity_store.lua — Persistência atômica de atividades (tools por turno) por sessão.
local json = require("json")
local common = require("session.store.common")
local M = {}

local function activities_dir()
  return common.join(common.SESSIONS_DIR, "activities")
end

local function ensure_dir()
  local dir = activities_dir()
  if common.mkdir_p then common.mkdir_p(dir) return dir end
  os.execute(string.format('mkdir -p "%s" 2>/dev/null', dir))
  return dir
end

local function file_path(session_id)
  if not common.is_valid_session_id(session_id) then return nil end
  local encoded = common.encode_session_id(session_id)
  return common.join(activities_dir(), encoded .. ".json")
end

local function read_raw(session_id)
  local path = file_path(session_id)
  if not path then return { session_id = session_id, tasks = {} } end
  local f = io.open(path, "r")
  if not f then return { session_id = session_id, tasks = {} } end
  local content = f:read("*a")
  f:close()
  if not content or content == "" then return { session_id = session_id, tasks = {} } end
  local ok, data = pcall(json.decode, content)
  if not ok or type(data) ~= "table" or type(data.tasks) ~= "table" then
    return { session_id = session_id, tasks = {} }
  end
  data.session_id = data.session_id or session_id
  return data
end

local function write_atomic(session_id, data)
  local path = file_path(session_id)
  if not path then return false end
  ensure_dir()
  local ok, encoded = pcall(json.encode, data)
  if not ok or type(encoded) ~= "string" then return false end
  local tmp = path .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then return false end
  f:write(encoded)
  f:close()
  local renamed = os.rename(tmp, path)
  if not renamed then
    os.remove(tmp)
    return false
  end
  return true
end

local function find_or_create_task(data, run_id, task_title, now)
  local id = tostring(run_id or "default")
  for _, task in ipairs(data.tasks) do
    if task.run_id == id then
      if task_title and task_title ~= "" and (not task.task_title or task.task_title == "") then
        task.task_title = task_title
      end
      return task
    end
  end
  local task = {
    run_id = id,
    task_title = (task_title and task_title ~= "") and task_title or nil,
    status = "running",
    started_at = now,
    updated_at = now,
    steps = {},
  }
  data.tasks[#data.tasks + 1] = task
  return task
end

local function status_from_event(event_type, payload)
  if event_type == "tool.denied" then return "denied" end
  if event_type == "tool.blocked" then return "failed" end
  if event_type == "tool.completed" then
    if payload.status == "cancelled" then return "cancelled" end
    if payload.success == true or payload.status == "succeeded" then return "succeeded" end
    return "failed"
  end
  return "running"
end

local function refresh_task_status(task, now)
  task.updated_at = now
  local has_running, has_fail = false, false
  for _, step in ipairs(task.steps) do
    if step.status == "running" then has_running = true end
    if step.status == "failed" or step.status == "denied" or step.status == "cancelled" then
      has_fail = true
    end
  end
  if has_running then task.status = "running"
  elseif has_fail then task.status = "failed"
  else task.status = "succeeded" end
end

function M.record_event(session_id, run_id, event_type, payload)
  if not session_id or not common.is_valid_session_id(session_id) then return false end
  if type(payload) ~= "table" then return false end
  local call_id = payload.toolCallId or payload.toolName
  if not call_id or call_id == "" then return false end
  local now = os.date("!%Y-%m-%dT%H:%M:%SZ")
  local data = read_raw(session_id)
  local task = find_or_create_task(data, run_id, payload.taskTitle, now)
  local step
  for _, item in ipairs(task.steps) do
    if item.tool_call_id == call_id then step = item; break end
  end
  if not step then
    step = { tool_call_id = call_id, started_at = now, status = "running" }
    task.steps[#task.steps + 1] = step
  end
  if payload.toolName and payload.toolName ~= "" then step.tool = payload.toolName end
  if payload.activity and payload.activity ~= "" then step.activity = payload.activity end
  if payload.detail and payload.detail ~= "" then step.detail = payload.detail end
  if payload.output ~= nil then step.output = payload.output end
  if payload.elapsedMs ~= nil then step.elapsed_ms = payload.elapsedMs end
  step.status = status_from_event(event_type, payload)
  step.updated_at = now
  refresh_task_status(task, now)
  return write_atomic(session_id, data)
end

function M.list(session_id)
  return read_raw(session_id)
end

function M.delete(session_id)
  local path = file_path(session_id)
  if not path then return false end
  os.remove(path)
  os.remove(path .. ".tmp")
  return true
end

return M
