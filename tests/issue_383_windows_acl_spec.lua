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
  local acl_ok, acl_output, details =
    require("tests.helpers.issue_383_permissions").check_acl(check, path)
  if not acl_ok then
    print("ACL OUTPUT: " .. tostring(acl_output))
    print("ACL DETAILS: " .. tostring(details and details.username)
      .. "; expected=" .. tostring(details and details.expected_entries)
      .. "; unexpected=" .. tostring(details and details.unexpected_entries)
      .. "; valid_user_entry=" .. tostring(details and details.valid_user_entry))
  end
else
  print("ERRO: " .. tostring(err))
end

os.execute("rmdir /s /q \"" .. path:gsub('"', '""') .. "\" >nul 2>nul")
print(string.format("\nISSUE #383 WINDOWS REAL ACL: %d/%d checks passed",
  pass, pass + fail))
if fail > 0 then print("FAILED: " .. table.concat(labels, " | ")) end
os.exit(fail == 0 and protected and 0 or 1)
