-- providers/openrouter.lua — OpenRouter (OpenAI-compatible)
local openai_list = require("providers.openai_models_list")

local M = {
  id      = "openrouter",
  name    = "OpenRouter",
  baseUrl = "https://openrouter.ai/api/v1",
  api     = "openai-completions",
  needs_key = true,
  key_hint  = "sk-or-...",
  docs    = "https://openrouter.ai/keys",
  -- Explícito por documentação/simetria — já era o fallback histórico
  -- hardcoded em models/resolve.lua, agora vem do próprio provedor.
  default_reasoning_style = "openrouter",
  models  = {
    {
      id            = "google/gemma-4-31b-it:free",
      name          = "Gemma 4 31B (Free)",
      reasoning     = true,
      default_effort = "high",
      input         = {"text"},
      cost          = {input=0, output=0, cacheRead=0, cacheWrite=0},
      contextWindow = 262144,
      maxTokens     = 4096,
    },
    {
      id            = "google/gemma-3-27b-it:free",
      name          = "Gemma 3 27B (Free)",
      reasoning     = false,
      input         = {"text"},
      cost          = {input=0, output=0, cacheRead=0, cacheWrite=0},
      contextWindow = 131072,
      maxTokens     = 4096,
    },
    {
      id            = "meta-llama/llama-4-maverick:free",
      name          = "Llama 4 Maverick (Free)",
      reasoning     = false,
      input         = {"text"},
      cost          = {input=0, output=0, cacheRead=0, cacheWrite=0},
      contextWindow = 131072,
      maxTokens     = 4096,
    },
    {
      id            = "deepseek/deepseek-r1:free",
      name          = "DeepSeek R1 (Free)",
      reasoning     = true,
      default_effort = "high",
      input         = {"text"},
      cost          = {input=0, output=0, cacheRead=0, cacheWrite=0},
      contextWindow = 163840,
      maxTokens     = 8192,
    },
    {
      id            = "openrouter/auto",
      name          = "OpenRouter Auto",
      reasoning     = false,
      input         = {"text", "image"},
      cost          = {input=0, output=0, cacheRead=0, cacheWrite=0},
      contextWindow = 200000,
      maxTokens     = 8192,
    },
  },
}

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
