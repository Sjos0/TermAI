-- Parser SSE incremental: aceita linhas ou chunks TCP arbitrariamente fragmentados.
local M = {}
local MAX_CAPTURE_BYTES, MAX_LINE_BYTES = 65536, 65536

function M.new(ctx, deps)
  local state = {
    body_parts = {}, body_bytes = 0, got_data = false,
    done_received = false, error_reason = nil, tc_acc = {}, stream_fresh = false,
  }
  local buffer = ""
  local function process_line(line)
    line = line:gsub("\r$", "")
    if not line:match("^data: ") then return end
    local data = line:sub(7)
    if data == "[DONE]" then state.got_data, state.done_received = true, true; return end
    local ok, chunk = pcall(deps.json.decode, data)
    if not ok or not chunk then return end
    if chunk.error then state.error_reason = chunk.error.message or "API error"; return end
    if not state.got_data then deps.ui.stream_confirm() end
    state.got_data = true
    local token_ok, fresh = deps.tokens_mod.process_tokens(ctx, chunk)
    if token_ok then state.stream_fresh = fresh end
    local choice = chunk.choices and chunk.choices[1]
    local delta = choice and choice.delta
    if not delta then return end
    local reasoning = delta.reasoning or delta.reasoning_content
    if reasoning and reasoning ~= "" then deps.ui.stream_reasoning(reasoning) end
    if delta.content and delta.content ~= "" then
      deps.thinking_parser.feed(delta.content, deps.ui.stream_reasoning, deps.ui.stream_token)
    end
    if delta.tool_calls then
      for _, tool_delta in ipairs(delta.tool_calls) do
        deps.tool_parser.feed(state.tc_acc, tool_delta)
      end
    end
  end

  function state:feed(chunk)
    if chunk == nil or self.done_received or self.error_reason then return 1 end
    if type(chunk) ~= "string" then return nil, "invalid_stream_chunk" end
    local remaining = MAX_CAPTURE_BYTES - self.body_bytes
    if remaining > 0 then
      self.body_parts[#self.body_parts + 1] = chunk:sub(1, remaining)
      self.body_bytes = self.body_bytes + math.min(#chunk, remaining)
    end
    buffer = buffer .. chunk
    if #buffer > MAX_LINE_BYTES and not buffer:find("\n", 1, true) then
      self.error_reason = "SSE line exceeds limit"
      return nil, "stream_line_too_large"
    end
    while true do
      local boundary = buffer:find("\n", 1, true)
      if not boundary then break end
      local ok_line, line_error = pcall(process_line, buffer:sub(1, boundary - 1))
      if not ok_line then
        self.error_reason = "erro interno no processamento SSE: " .. tostring(line_error)
        return nil, self.error_reason
      end
      buffer = buffer:sub(boundary + 1)
      if self.done_received or self.error_reason then break end
    end
    return 1
  end

  function state:finish()
    if buffer ~= "" and not self.done_received and not self.error_reason then process_line(buffer) end
    self.body = table.concat(self.body_parts)
    self.body_parts = nil
    self.feed = nil
    return self
  end
  return state
end

return M
