local M = {}

function M.authenticate(request, store, required_scope)
  local header = request.headers.authorization
  local token = type(header) == "string" and header:match("^[Bb]earer%s+([0-9a-f]+)$") or nil
  if not token then return nil, "invalid_token" end
  local device, err = store.authenticate(token, required_scope)
  if not device then
    if err and err.code == "insufficient_scope" then return nil, "insufficient_scope" end
    return nil, "invalid_token"
  end
  return device
end

return M
