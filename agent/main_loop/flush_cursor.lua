-- flush_cursor.lua — Rebaseia o cursor por identidade estável, não por posição.
local M = {}

function M.capture(ctx, next_index)
  if type(next_index) ~= "number" or next_index <= 2 then return nil end
  local previous = ctx.msgs[next_index - 1]
  return previous and previous._session_entry_id or nil
end

function M.rebase(ctx, anchor_id)
  if not anchor_id then return 2 end
  for index, message in ipairs(ctx.msgs or {}) do
    if message._session_entry_id == anchor_id then return index + 1 end
  end
  -- Se a âncora foi condensada, reprocessar é seguro; pular mensagens não é.
  return 2
end

return M
