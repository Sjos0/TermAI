-- providers/nvidia.lua — NVIDIA NIM (OpenAI-compatible)
local openai_list = require("providers.openai_models_list")

local M = {
  id      = "nvidia",
  name    = "NVIDIA NIM",
  baseUrl = "https://integrate.api.nvidia.com/v1",
  api     = "openai-completions",
  needs_key = true,
  key_hint  = "nvapi-...",
  docs    = "https://build.nvidia.com",
  models  = {
    {
      id            = "nvidia/nemotron-3-super-120b-a12b",
      name          = "Nemotron 3 Super 120B",
      reasoning     = true,
      reasoning_style = "chat_template_kwargs",
      input         = {"text"},
      cost          = {input=0, output=0, cacheRead=0, cacheWrite=0},
      contextWindow = 262144,
      maxTokens     = 8192,
    },
    {
      id            = "moonshotai/kimi-k2.5",
      name          = "Kimi K2.5 (NVIDIA)",
      reasoning     = true,
      reasoning_style = "chat_template_kwargs",
      input         = {"text"},
      cost          = {input=0, output=0, cacheRead=0, cacheWrite=0},
      contextWindow = 262144,
      maxTokens     = 8192,
    },
    {
      id            = "minimaxai/minimax-m2.5",
      name          = "Minimax M2.5 (NVIDIA)",
      reasoning     = true,
      reasoning_style = "chat_template_kwargs",
      input         = {"text"},
      cost          = {input=0, output=0, cacheRead=0, cacheWrite=0},
      contextWindow = 196608,
      maxTokens     = 8192,
    },
    {
      id            = "minimaxai/minimax-m3",
      name          = "Minimax M3 (NVIDIA)",
      reasoning     = true,
      reasoning_style = "chat_template_thinking_mode",
      input         = {"text", "image"},
      cost          = {input=0, output=0, cacheRead=0, cacheWrite=0},
      contextWindow = 1000000,
      maxTokens     = 32000,
    },
    {
      id            = "z-ai/glm-5.2",
      name          = "GLM 5.2 (NVIDIA)",
      reasoning     = false,
      input         = {"text"},
      cost          = {input=0, output=0, cacheRead=0, cacheWrite=0},
      contextWindow = 1000000,
      maxTokens     = 32000,
    },
    {
      id            = "z-ai/glm5",
      name          = "GLM 5 (NVIDIA)",
      reasoning     = true,
      reasoning_style = "chat_template_kwargs",
      input         = {"text"},
      cost          = {input=0, output=0, cacheRead=0, cacheWrite=0},
      contextWindow = 202752,
      maxTokens     = 8192,
    },
    {
      id            = "z-ai/glm-5.1",
      name          = "GLM 5.1 (NVIDIA)",
      reasoning     = true,
      reasoning_style = "chat_template_kwargs",
      input         = {"text"},
      cost          = {input=0, output=0, cacheRead=0, cacheWrite=0},
      contextWindow = 202752,
      maxTokens     = 131072,
    },
  },
}

-- Lista modelos do endpoint /v1/models (requer API key no store do provedor).
-- Preferência: key ativa do store; se ausente, tenta sem auth (pode falhar).
function M.fetch_remote_models()
  local api_key = nil
  local ok_keys, keys_mod = pcall(require, "models.keys")
  if ok_keys and keys_mod and keys_mod.active then
    api_key = keys_mod.active(M.id)
  end
  if (not api_key or api_key == "") then
    local ok_store, store = pcall(require, "models.store")
    if ok_store and store then
      local prov = store.data().providers[M.id]
      if prov and type(prov.apiKey) == "string" and prov.apiKey ~= "" then
        api_key = prov.apiKey
      end
    end
  end
  return openai_list.fetch(M.baseUrl, api_key)
end

function M.find_curated(bare_id)
  if type(bare_id) ~= "string" then return nil end
  for _, m in ipairs(M.models) do
    if m.id == bare_id then return m end
  end
  return nil
end

return M
