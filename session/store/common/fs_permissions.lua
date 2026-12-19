local M = {}

local function command_succeeded(ok, _, code)
  return ok == true or ok == 0 or code == 0
end

local function failure(name, ok, reason, code)
  local status = code or reason or ok
  return false, "não foi possível aplicar permissões privadas (" .. name
    .. ", status=" .. tostring(status) .. ")"
end

function M.apply(path, separator, shell_quote)
  if separator == "\\" then
    local reset_command = "icacls " .. shell_quote(path) .. " /reset >nul 2>nul"
    local reset_ok, reset_reason, reset_code = os.execute(reset_command)
    if not command_succeeded(reset_ok, reset_reason, reset_code) then
      return failure("icacls /reset", reset_ok, reset_reason, reset_code)
    end

    local acl_command = "icacls " .. shell_quote(path) .. " /inheritance:r /grant:r "
      .. shell_quote((os.getenv("USERNAME") or "") .. ":(OI)(CI)F") .. " >nul 2>nul"
    local acl_ok, acl_reason, acl_code = os.execute(acl_command)
    if not command_succeeded(acl_ok, acl_reason, acl_code) then
      return failure("icacls ACL restritiva", acl_ok, acl_reason, acl_code)
    end
    return true
  end

  local chmod_command = "chmod 700 " .. shell_quote(path) .. " >/dev/null 2>&1"
  local chmod_ok, chmod_reason, chmod_code = os.execute(chmod_command)
  if not command_succeeded(chmod_ok, chmod_reason, chmod_code) then
    return failure("chmod 700", chmod_ok, chmod_reason, chmod_code)
  end
  return true
end


-- Apply owner-only file permissions to persisted credentials and journals.
function M.apply_file(path, separator, shell_quote)
  if separator == "\\" then
    local reset = "icacls " .. shell_quote(path) .. " /reset >nul 2>nul"
    local reset_ok, reset_reason, reset_code = os.execute(reset)
    if not command_succeeded(reset_ok, reset_reason, reset_code) then
      return failure("icacls file /reset", reset_ok, reset_reason, reset_code)
    end
    local acl = "icacls " .. shell_quote(path) .. " /inheritance:r /grant:r "
      .. shell_quote((os.getenv("USERNAME") or "") .. ":F") .. " >nul 2>nul"
    local acl_ok, acl_reason, acl_code = os.execute(acl)
    if not command_succeeded(acl_ok, acl_reason, acl_code) then
      return failure("icacls file ACL", acl_ok, acl_reason, acl_code)
    end
    return true
  end
  local command = "chmod 600 " .. shell_quote(path) .. " >/dev/null 2>&1"
  local ok, reason, code = os.execute(command)
  if not command_succeeded(ok, reason, code) then
    return failure("chmod 600", ok, reason, code)
  end
  return true
end

return M
