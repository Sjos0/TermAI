-- exec deve funcionar sem a pasta temporária do Termux (VPS).
package.path = "./?.lua;" .. package.path
local real_open, real_getenv = io.open, os.getenv
local home = os.tmpname() .. "_home"
os.getenv = function(k)
  if k == "TMPDIR" then return nil end
  if k == "HOME" then return home end
  return real_getenv(k)
end
io.open = function(p, m)
  if p:find("^/data/data/") or p:find("^/tmp/[^/]+$") then return nil, "read-only" end
  return real_open(p, m)
end
local r = require("tools.exec.executor").run("echo ola", 5)
io.open, os.getenv = real_open, real_getenv
os.execute("rm -rf '" .. home .. "'")
assert(r.output:find("ola", 1, true), "exec falhou: " .. tostring(r.output))
print("OK exec_tmpdir_vps_spec")
