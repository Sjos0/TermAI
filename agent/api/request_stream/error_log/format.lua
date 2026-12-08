local json = require("json")
local M = {}

-- Extract useful provider fields instead of logging only a generic message.
function M.describe(err)
  if type(err) ~= "table" then return tostring(err) end
  local parts = { err.message or "erro sem mensagem" }
  if err.type then parts[#parts + 1] = "tipo=" .. tostring(err.type) end
  if err.code then parts[#parts + 1] = "code=" .. tostring(err.code) end
  if err.param then parts[#parts + 1] = "param=" .. tostring(err.param) end
  return table.concat(parts, " | ")
end

local function describe_problem(ed)
  local parts = { ed.title or "erro sem título" }
  if ed.detail then parts[#parts + 1] = ed.detail end
  if ed.status then parts[#parts + 1] = "status=" .. tostring(ed.status) end
  return table.concat(parts, " | ")
end

-- Parse OpenAI, array-wrapped, flat and RFC7807 provider error bodies.
function M.extract_from_body(body)
  if not body or body == "" then return nil end
  local ok, decoded = pcall(json.decode, body)
  if not ok or type(decoded) ~= "table" then return nil end
  if decoded.error then return M.describe(decoded.error) end
  if decoded[1] and decoded[1].error then return M.describe(decoded[1].error) end
  if decoded.title and decoded.status then return describe_problem(decoded) end
  if decoded.message then return M.describe(decoded) end
  return nil
end

return M
