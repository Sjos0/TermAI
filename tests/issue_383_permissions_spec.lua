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

local tmp = require("tests.helpers.tmp")
local real_execute = os.execute
local original_config = package.config

if original_config:sub(1, 1) == "\\" then
  print("SKIP: falha POSIX chmod — ambiente Windows")
else
  local fs = require("session.store.common.fs")
  local path = tmp.name("issue_383_chmod_failure")
  local chmod_calls = 0
  os.execute = function(command)
    if command:match("^chmod 700 ") then
      chmod_calls = chmod_calls + 1
      return nil, "exit", 1
    end
    return real_execute(command)
  end

  local ok, err = fs.ensure_directory(path)
  check(ok == false and type(err) == "string" and err:find("chmod", 1, true) ~= nil,
    "falha de chmod rejeita a criação do diretório com erro explícito")
  check(chmod_calls == 1, "chmod foi realmente executado na primeira tentativa")

  os.execute = function(command)
    if command:match("^chmod 700 ") then chmod_calls = chmod_calls + 1 end
    return real_execute(command)
  end
  check(fs.ensure_directory(path) == true,
    "nova tentativa reaplica permissões antes de aceitar o diretório")
  check(chmod_calls == 2,
    "falha anterior não foi armazenada no cache como diretório protegido")

  local pipe = io.popen("stat -c '%a' '" .. path .. "' 2>/dev/null"
    .. " || stat -f '%Lp' '" .. path .. "' 2>/dev/null", "r")
  local mode = pipe and pipe:read("*l") or nil
  if pipe then pipe:close() end
  check(mode == "700", "nova tentativa efetivamente aplica modo POSIX 700")
end

os.execute = real_execute
tmp.cleanup()
print(string.format("\nISSUE #383 POSIX PERMISSIONS: %d/%d checks passed", pass, pass + fail))
if fail > 0 then print("FAILED: " .. table.concat(labels, " | ")) end
os.exit(fail == 0 and 0 or 1)
