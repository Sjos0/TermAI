local M = {}

-- Convert provider JSON or transport failures into a safe diagnostic string.
function M.error(rep, decode_error)
  if type(rep) == "table" and rep.error then
    local err = rep.error
    if type(err) == "table" then return err.message or err.code or "Erro do provedor" end
    return tostring(err)
  end
  return decode_error or "Resposta síncrona sem choices"
end

return M
