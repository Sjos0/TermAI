-- session/store/file_lock.lua — Locks POSIX entre processos para transcripts.
-- O lock compartilhado acompanha o descritor em cache; reescritas exigem lock exclusivo.
local M = {}
local available

local owner_pid = tonumber(os.getenv("PPID"))
if not owner_pid then
  local owner = io.popen("echo $PPID", "r")
  owner_pid = owner and tonumber(owner:read("*l")) or nil
  if owner then owner:close() end
end

local function shell_quote(value)
  return "'" .. value:gsub("'", "'\\''") .. "'"
end

function M.available()
  if available ~= nil then return available end
  local pipe = io.popen("command -v flock >/dev/null 2>&1 && echo yes", "r")
  if not pipe then
    available = false
    return false
  end
  available = pipe:read("*l") == "yes"
  pipe:close()
  return available
end

local function acquire(path, mode, wait_seconds)
  if type(path) ~= "string" or path == "" or not M.available() then return nil end
  local flag = mode == "shared" and "-s" or "-x"
  if not owner_pid then return nil end
  local command = "flock " .. flag .. " -w " .. tostring(wait_seconds)
    .. " " .. shell_quote(path)
    .. " sh -c 'echo $$; while kill -0 " .. tostring(owner_pid)
    .. " 2>/dev/null; do sleep 1; done' 2>/dev/null"
  local pipe = io.popen(command, "r")
  if not pipe then return nil end
  local pid = pipe:read("*l")
  if not pid or not pid:match("^%d+$") then
    pipe:close()
    return nil
  end

  local lock = { released = false }
  function lock:release()
    if self.released then return true end
    self.released = true
    os.execute("kill -TERM " .. pid .. " 2>/dev/null")
    local ok = pipe:close()
    return ok == true
  end
  return lock
end

function M.acquire_shared(path)
  return acquire(path, "shared", 2)
end

function M.acquire_exclusive(path)
  return acquire(path, "exclusive", 1)
end

return M
