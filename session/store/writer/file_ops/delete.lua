-- delete.lua — Exclui transcript somente quando nenhum append concorrente o usa.
local with_exclusive = require("session.store.writer.file_ops.with_exclusive")

return function(session_id)
  return with_exclusive(session_id, function(path)
    return os.remove(path) == true
  end)
end
