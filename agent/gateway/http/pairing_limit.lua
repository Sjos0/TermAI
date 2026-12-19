local M = {}

function M.allow(conn, state)
  local ok, address = pcall(function() return conn:getpeername() end)
  local peer = ok and type(address) == "string" and address or "unknown"
  local now = os.time()
  state.pairing_attempts = state.pairing_attempts or {}
  local count = 0
  for key, item in pairs(state.pairing_attempts) do
    if now - item.startedAt >= 60 then state.pairing_attempts[key] = nil
    else count = count + 1 end
  end
  local global = state.pairing_global
  if not global or now - global.startedAt >= 60 then
    global = { startedAt = now, count = 0 }
    state.pairing_global = global
  end
  global.count = global.count + 1
  if global.count > 30 then return false end

  local entry = state.pairing_attempts[peer]
  if not entry then
    if count >= 128 then return false end
    entry = { startedAt = now, count = 0 }
    state.pairing_attempts[peer] = entry
  elseif now - entry.startedAt >= 60 then
    entry.startedAt, entry.count = now, 0
  end
  entry.count = entry.count + 1
  return entry.count <= 5
end

return M
