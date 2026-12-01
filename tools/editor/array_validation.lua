-- tools/editor/array_validation.lua — Validação de arrays recebidos do JSON.
local M = {}
local json = require("json")

function M.is_dense(value)
  if type(value) ~= "table" then return false end
  local count, highest = 0, 0
  for key in pairs(value) do
    if type(key) ~= "number" or key < 1 or key % 1 ~= 0 or value[key] == json.null then
      return false
    end
    count = count + 1
    if key > highest then highest = key end
  end
  -- O parser de Edit preserva null; a contagem também detecta lacunas internas.
  return count > 0 and count == highest and #value == highest
end

return M
