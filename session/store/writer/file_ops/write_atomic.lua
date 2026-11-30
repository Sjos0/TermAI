-- write_atomic.lua — Substitui um arquivo temporário por rename POSIX.
local common = require("session.store.common")

return function(path, content)
  local tmp_file = path .. ".tmp"
  if not common.prepare_temp_file(tmp_file) then return false end
  local file = io.open(tmp_file, "w")
  if not file then return false end
  local wrote = file:write(content)
  local flushed = wrote and file:flush()
  local closed = file:close()
  if not wrote or not flushed or not closed then
    os.remove(tmp_file)
    return false
  end
  if not os.rename(tmp_file, path) then
    os.remove(tmp_file)
    return false
  end
  return true
end
