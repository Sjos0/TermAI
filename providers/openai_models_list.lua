-- providers/openai_models_list.lua — Lista modelos via GET {baseUrl}/models
-- (OpenAI-compatible). Usado por providers built-in e custom.
-- Nunca lança: retorna nil, err em qualquer falha.
local json = require("json")
local security = require("agent.security")

local M = {}

--- GET {base_url}/models com Authorization Bearer (opcional).
-- @param base_url string  ex: https://integrate.api.nvidia.com/v1
-- @param api_key  string|nil
-- @return table|nil, string|nil  lista de {id=...} ou nil, mensagem de erro
function M.fetch(base_url, api_key)
  if type(base_url) ~= "string" or base_url == "" then
    return nil, "baseUrl ausente"
  end

  local safe_url, bad = security.is_safe(base_url)
  if not safe_url then
    return nil, "baseUrl contém caractere inválido: " .. tostring(bad)
  end

  -- Normaliza: remove barra final; anexa /models
  local url = base_url:gsub("/+$", "") .. "/models"

  local auth = ""
  if type(api_key) == "string" and api_key ~= "" then
    local safe_key, bad_key = security.is_safe(api_key)
    if not safe_key then
      return nil, "API key contém caractere inválido: " .. tostring(bad_key)
    end
    auth = ' -H "Authorization: Bearer ' .. api_key .. '"'
  end

  local cmd = string.format(
    'curl -s -w "\\n%%{http_code}" --connect-timeout 5 --max-time 15 "%s"%s 2>/dev/null',
    url, auth)

  local h = io.popen(cmd)
  if not h then return nil, "Não foi possível executar curl" end
  local r = h:read("*a") or ""
  h:close()

  local body, http_code = r:match("^(.-)\n(%d+)$")
  if not body then return nil, "Sem resposta da API" end
  http_code = tonumber(http_code)
  if http_code ~= 200 then
    return nil, "HTTP " .. tostring(http_code)
  end

  local ok, data = pcall(json.decode, body)
  if not ok or type(data) ~= "table" then
    return nil, "JSON inválido na resposta"
  end

  local raw = data.data
  if type(raw) ~= "table" then
    return nil, "Resposta sem campo data[]"
  end

  local list = {}
  for _, item in ipairs(raw) do
    if type(item) == "table" and type(item.id) == "string" and item.id ~= "" then
      list[#list + 1] = {
        id       = item.id,
        created  = item.created,
        owned_by = item.owned_by,
        object   = item.object,
      }
    end
  end

  if #list == 0 then return nil, "Nenhum modelo na lista remota" end
  return list
end

return M
