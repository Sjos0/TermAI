-- common/fs.lua — Operações portáveis de filesystem.
local M = {}
local SEP = package.config:sub(1, 1)
local ensured_directories = {}
M.PATH_SEP = SEP

local function shell_quote(value)
  if SEP == "\\" then return '"' .. value:gsub('"', '""') .. '"' end
  return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function is_reparse_point(path)
  local script = "$p=Get-Item -LiteralPath '" .. path:gsub("'", "''")
    .. "' -Force -ErrorAction SilentlyContinue; if ($p -and "
    .. "($p.Attributes -band [IO.FileAttributes]::ReparsePoint)) { Write-Output yes } "
    .. "else { Write-Output no }"
  local pipe = io.popen("powershell -NoProfile -NonInteractive -Command "
    .. shell_quote(script) .. " 2>nul", "r")
  if not pipe then return true end
  local result = pipe:read("*l")
  pipe:close()
  return result ~= "no"
end

local function command_succeeded(ok, _, code)
  return ok == true or ok == 0 or code == 0
end

function M.is_symlink(path)
  if SEP == "\\" then return is_reparse_point(path) end
  local pipe = io.popen("if test -L " .. shell_quote(path)
    .. "; then echo yes; else echo no; fi", "r")
  if not pipe then return true end
  local result = pipe:read("*l")
  pipe:close()
  if result == "yes" then return true end
  return result ~= "no"
end

local function path_has_symlink(path)
  local current = ""
  if SEP == "\\" then
    local drive = path:match("^(%a:)")
    if drive then current = drive .. SEP; path = path:sub(3) end
  elseif path:sub(1, 1) == "/" then
    current = "/"
  end
  for segment in path:gmatch("[^/\\\\]+") do
    if current == "" or current:sub(-1) == SEP then
      current = current .. segment
    else
      current = current .. SEP .. segment
    end
    if M.is_symlink(current) then return true end
  end
  return false
end
M.path_has_symlink = path_has_symlink

function M.ensure_directory(path)
  if path_has_symlink(path) then return false, "diretório contém symlink" end
  if ensured_directories[path] then return true end
  local command
  if SEP == "\\" then
    command = "if not exist " .. shell_quote(path) .. " mkdir " .. shell_quote(path)
      .. " >nul 2>nul"
  else
    command = "mkdir -p " .. shell_quote(path) .. " >/dev/null 2>&1"
  end
  local created, create_reason, create_code = os.execute(command)
  if not command_succeeded(created, create_reason, create_code) then
    return false, "não foi possível criar o diretório de armazenamento"
  end
  if path_has_symlink(path) then return false, "diretório contém symlink" end
  local permissions_command
  if SEP == "\\" then
    -- Remove ACEs explícitas antigas antes de restringir a ACL ao usuário atual.
    permissions_command = "icacls " .. shell_quote(path)
      .. " /reset /inheritance:r /grant:r "
      .. shell_quote((os.getenv("USERNAME") or "") .. ":(OI)(CI)F")
      .. " >nul 2>nul"
  else
    permissions_command = "chmod 700 " .. shell_quote(path) .. " >/dev/null 2>&1"
  end
  local permissions_ok, permissions_reason, permissions_code =
    os.execute(permissions_command)
  if not command_succeeded(permissions_ok, permissions_reason, permissions_code) then
    local command_name = SEP == "\\" and "icacls" or "chmod 700"
    local status = permissions_code or permissions_reason or permissions_ok
    return false, "não foi possível aplicar permissões privadas (" .. command_name
      .. ", status=" .. tostring(status) .. ")"
  end
  if path_has_symlink(path) then return false, "diretório contém symlink" end
  ensured_directories[path] = true
  return true
end

function M.list_files(path)
  local command
  if SEP == "\\" then
    command = "cmd /c dir /b /a-d " .. shell_quote(path) .. " 2>nul"
  else
    command = "find " .. shell_quote(path) .. " -type f -print 2>/dev/null"
  end
  local pipe = io.popen(command, "r")
  if not pipe then return {} end
  local files = {}
  local normalized = path:gsub("[/\\]+$", "")
  for entry in pipe:lines() do
    local name = entry:gsub("[/\\]+$", ""):match("([^/\\]+)$")
    local parent = entry:gsub("[/\\]+$", ""):match("^(.*)[/\\][^/\\]+$")
    if name and (SEP == "\\" or parent == normalized) then files[#files + 1] = name end
  end
  pipe:close()
  table.sort(files)
  return files
end

function M.list_directories(path)
  local command
  if SEP == "\\" then
    command = "cmd /c dir /b /ad " .. shell_quote(path) .. " 2>nul"
  else
    command = "find " .. shell_quote(path) .. " -type d -print 2>/dev/null"
  end
  local pipe = io.popen(command, "r")
  if not pipe then return {} end
  local dirs = {}
  local normalized = path:gsub("[/\\]+$", "")
  for entry in pipe:lines() do
    local name = entry:gsub("[/\\]+$", ""):match("([^/\\]+)$")
    local parent = entry:gsub("[/\\]+$", ""):match("^(.*)[/\\][^/\\]+$")
    if name and (SEP == "\\" or (parent == normalized and entry:gsub("[/\\]+$", "") ~= normalized)) then
      dirs[#dirs + 1] = name
    end
  end
  pipe:close()
  table.sort(dirs)
  return dirs
end

function M.prepare_temp_file(path)
  if M.is_symlink(path) then return false end
  os.remove(path)
  return true
end

return M
