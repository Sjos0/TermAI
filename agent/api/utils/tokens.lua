local M = {}

-- Strip hidden reasoning tags while avoiding pattern work for ordinary text.
function M.strip_thinking_tags(text)
  if not text or not text:find("<", 1, true) then return text end
  text = text:gsub("<[Tt]hink[^>]*>.-</[Tt]hink>", "")
  return text:gsub("<[Tt]hought[^>]*>.-</[Tt]hought>", "")
end

-- Estimate token usage from message character counts and per-message overhead.
function M.estimate_tokens(msgs)
  local total_chars, msg_count = 0, 0
  for i = 1, #msgs do
    local msg = msgs[i]
    if msg then
      total_chars = total_chars + #(msg.content or "")
      msg_count = msg_count + 1
    end
  end
  return math.ceil(total_chars / 3.5) + (msg_count * 4)
end

-- Keep the local token estimate from falling below the current conversation size.
function M.ensure_tokens(ctx)
  local estimated = M.estimate_tokens(ctx.msgs)
  if not ctx.tokens or ctx.tokens == 0 or ctx.tokens < estimated then ctx.tokens = estimated end
end

return M
