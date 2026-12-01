package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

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

local real_execute, real_popen, real_getenv = os.execute, io.popen, os.getenv
local original_config = package.config
package.config = "\\\n;\n?\n!\n-"

local reset_calls, acl_calls = 0, 0
io.popen = function(command, mode)
  if command:find("powershell", 1, true) then
    return {
      read = function() return "no" end,
      close = function() return true, "exit", 0 end,
    }
  end
  return real_popen(command, mode)
end
os.execute = function(command)
  if command:find("icacls ", 1, true) and command:find("/reset", 1, true) then
    reset_calls = reset_calls + 1
    return true, "exit", 0
  end
  if command:find("icacls ", 1, true) and command:find("/inheritance:r", 1, true) then
    acl_calls = acl_calls + 1
    if acl_calls == 1 then return nil, "exit", 1 end
    return true, "exit", 0
  end
  if command:find("if not exist ", 1, true) then return true, "exit", 0 end
  return real_execute(command)
end

package.loaded["session.store.common.fs"] = nil
local fs = require("session.store.common.fs")
local path = "C:\\Temp\\TermAI-issue-383-permissions"
local ok, err = fs.ensure_directory(path)
check(ok == false and type(err) == "string" and err:find("icacls", 1, true) ~= nil,
  "falha simulada do icacls rejeita a operação com erro explícito")
check(reset_calls == 1 and acl_calls == 1,
  "icacls reset e aplicação de ACL foram executados na primeira tentativa")
check(fs.ensure_directory(path) == true,
  "nova tentativa Windows reaplica a ACL antes de aceitar o diretório")
check(reset_calls == 2 and acl_calls == 2,
  "falha da ACL não foi armazenada no cache como diretório protegido")

package.loaded["tests.helpers.issue_383_permissions"] = nil
local permission_checks = require("tests.helpers.issue_383_permissions")
os.getenv = function(name)
  if name == "USERNAME" then return "sam" end
  return real_getenv(name)
end

local function inspect_acl(output)
  io.popen = function()
    return {
      read = function() return output end,
      close = function() return true, "exit", 0 end,
    }
  end
  local results = {}
  permission_checks.check_acl(function(value) results[#results + 1] = value end,
    "C:\\Temp\\TermAI-issue-383-acl")
  return results
end

local valid = inspect_acl("C:\\Temp\\TermAI-issue-383-acl\n  HOST\\sam:(OI)(CI)(F)\n")
check(valid[1] == true and valid[2] == true,
  "verificação ACL aceita somente o usuário atual com Full Control")
local invalid = inspect_acl("C:\\Temp\\TermAI-issue-383-acl\n"
  .. "  HOST\\sam:(I)(OI)(CI)(F)\n  Everyone:(F)\n")
check(invalid[1] == true and invalid[2] == false,
  "verificação ACL rejeita ACE herdada e principal adicional")

os.execute, io.popen, os.getenv, package.config =
  real_execute, real_popen, real_getenv, original_config
package.loaded["session.store.common.fs"] = nil
package.loaded["tests.helpers.issue_383_permissions"] = nil

print(string.format("\nISSUE #383 WINDOWS PERMISSIONS: %d/%d checks passed",
  pass, pass + fail))
if fail > 0 then print("FAILED: " .. table.concat(labels, " | ")) end
os.exit(fail == 0 and 0 or 1)
