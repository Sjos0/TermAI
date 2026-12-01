package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

if package.config:sub(1, 1) ~= "\\" then
  print("SKIP: ACL efetiva requer Windows")
  os.exit(0)
end

local pass, fail, labels = 0, 0, {}
local function check(ok, label)
  if ok then
    pass = pass + 1
    print("OK:   " .. label)
  else
    fail = fail + 1
    labels[#labels + 1] = label
    print("FAIL: " .. label)
  end
end

local temp = os.getenv("TEMP") or os.getenv("TMP") or "C:\\Windows\\Temp"
local path = temp .. "\\TermAI-acl-" .. tostring(os.time())
  .. "-" .. tostring(math.random(1000000))
local fs = require("session.store.common.fs")
local protected, err = fs.ensure_directory(path)
check(protected == true, "diretório temporário é protegido por icacls")
if protected then
  require("tests.helpers.issue_383_permissions").check_acl(check, path)
else
  print("ERRO: " .. tostring(err))
  local function debug_command(command)
    local pipe = io.popen(command .. " 2>&1", "r")
    local output = pipe and pipe:read("*a") or "<io.popen indisponível>"
    local status, reason, code
    if pipe then status, reason, code = pipe:close() end
    print("DEBUG CMD: " .. command)
    print("DEBUG OUTPUT: " .. tostring(output))
    print("DEBUG EXIT: " .. tostring(status) .. "/" .. tostring(reason) .. "/" .. tostring(code))
  end
  local quoted_path = '"' .. path:gsub('"', '""') .. '"'
  local username = os.getenv("USERNAME") or ""
  debug_command("whoami")
  debug_command("if exist " .. quoted_path .. " (echo exists) else (echo missing)")
  debug_command("icacls " .. quoted_path)
  debug_command("icacls " .. quoted_path .. " /reset")
  debug_command("icacls " .. quoted_path .. " /inheritance:r /grant:r \"" .. username .. ":(OI)(CI)F\"")
  debug_command("icacls " .. quoted_path .. " /reset /inheritance:r /grant:r \"" .. username .. ":(OI)(CI)F\"")
end

os.execute("rmdir /s /q \"" .. path:gsub('"', '""') .. "\" >nul 2>nul")
print(string.format("\nISSUE #383 WINDOWS REAL ACL: %d/%d checks passed",
  pass, pass + fail))
if fail > 0 then print("FAILED: " .. table.concat(labels, " | ")) end
os.exit(fail == 0 and protected and 0 or 1)
