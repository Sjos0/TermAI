-- history_loader.lua — Hidrata o contexto sem executar qualquer UI/replay.
local session = require("session")
local api = require("agent.api")
local prompt = require("prompt")
local tools = require("tools")
local M = {}

function M.load(ctx, history, rebuild_system)
  if rebuild_system then
    ctx.msgs = {{
      role = "system",
      content = prompt.build(ctx.workspace, tools, session.current(), ctx.cfg),
    }}
    ctx.tokens, ctx.session_files = 0, nil
  end

  history = history or session.load_history()
  for _, msg in ipairs(history) do
    local content = msg.content or ""
    if msg.pasted_texts then
      for index, raw_text in pairs(msg.pasted_texts) do
        local safe_text = raw_text:gsub("%%", "%%%%")
        content = content:gsub("%[pasted_text#" .. index .. "[^%]]*%]", safe_text)
      end
    end
    local entry = { role = msg.role, content = content }
    if msg.tool_calls then entry.tool_calls = msg.tool_calls end
    if msg.tool_call_id then entry.tool_call_id = msg.tool_call_id end
    ctx.msgs[#ctx.msgs + 1] = entry
  end

  if history._session_files then ctx.session_files = history._session_files end
  if #history > 0 then
    local saved, fresh = session.load_session_tokens()
    if saved > 0 and fresh then
      ctx.tokens = saved
    elseif saved > 0 then
      local estimated = api.estimate_tokens(ctx.msgs)
      ctx.tokens = saved > estimated and saved or estimated
    else
      ctx.tokens = api.estimate_tokens(ctx.msgs)
    end
  elseif rebuild_system then
    ctx.tokens = 0
  end
  ctx.session_id = session.current()
  return history
end

return M
