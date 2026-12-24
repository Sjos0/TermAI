-- agent/runtime/secret_mask.lua — Mascara segredos e trunca saídas antes de sair da VPS.
local redact = require("tools.subagents.redact")
local M = {}

local DEFAULT_MAX_BYTES = 2000

local function mask_assignment(s, key)
  local pat_quoted = "(" .. key .. "%s*[:=]%s*)([\"'])[^\"']+%2"
  local pat_bare = "(" .. key .. "%s*[:=]%s*)[^%s\"'&,;}]+"
  s = s:gsub(pat_quoted, "%1%2[REDACTED]%2")
  s = s:gsub(pat_bare, "%1[REDACTED]")
  return s
end

-- Corta string UTF-8 em até max_bytes sem partir caractere multibyte (acentos/emojis) no meio.
local function utf8_safe_cut(s, max_bytes)
  if #s <= max_bytes then return s end
  local cut = max_bytes
  -- Se o próximo byte após o corte é continuação (0x80..0xBF), recua até o byte inicial do codepoint.
  local next_b = s:byte(cut + 1)
  if next_b and next_b >= 0x80 and next_b <= 0xBF then
    while cut > 0 do
      local b = s:byte(cut)
      cut = cut - 1
      if b < 0x80 or b >= 0xC0 then break end
    end
  end
  return s:sub(1, cut)
end

local SENSITIVE_KEYS = {
  "api_key", "API_KEY", "apikey", "APIKEY",
  "token", "TOKEN", "auth_token", "AUTH_TOKEN", "access_token", "ACCESS_TOKEN",
  "secret", "SECRET", "client_secret", "CLIENT_SECRET", "private_key", "PRIVATE_KEY",
  "password", "PASSWORD", "passwd", "PASSWD",
  "x%-api%-key", "X%-API%-KEY", "x%-goog%-api%-key", "X%-GOOG%-API%-KEY",
  "x%-termai%-proxy%-auth", "X%-Termai%-Proxy%-Auth",
}

function M.mask(value)
  local s = redact.clean(tostring(value or ""))
  -- Cabeçalhos HTTP com dois-pontos fora da lista do redact de subagentes
  s = s:gsub("([Xx]%-[Aa][Pp][Ii]%-[Kk][Ee][Yy]:%s*)[^%s\"']+", "%1[REDACTED]")
  s = s:gsub("([Xx]%-[Gg][Oo][Oo][Gg]%-[Aa][Pp][Ii]%-[Kk][Ee][Yy]:%s*)[^%s\"']+", "%1[REDACTED]")
  s = s:gsub("([Xx]%-[Tt][Ee][Rr][Mm][Aa][Ii]%-[Pp][Rr][Oo][Xx][Yy]%-[Aa][Uu][Tt][Hh]:%s*)[^%s\"']+", "%1[REDACTED]")
  -- Prefixos comuns de chaves/tokens
  s = s:gsub("AIza[%w_%-]+", "AIza***")
  s = s:gsub("xox[baprs]%-[%w_%-]+", "xox***")
  s = s:gsub("AKIA[0-9A-Z]+", "AKIA***")
  -- Query strings com parâmetros sensíveis
  s = s:gsub("([?&]key=)[^&%s\"']+", "%1[REDACTED]")
  s = s:gsub("([?&]api_key=)[^&%s\"']+", "%1[REDACTED]")
  s = s:gsub("([?&]token=)[^&%s\"']+", "%1[REDACTED]")
  s = s:gsub("([?&]access_token=)[^&%s\"']+", "%1[REDACTED]")
  s = s:gsub("([?&]secret=)[^&%s\"']+", "%1[REDACTED]")
  -- Atribuições do tipo KEY=valor ou "token": "valor"
  for _, key in ipairs(SENSITIVE_KEYS) do
    s = mask_assignment(s, key)
  end
  -- JSON com aspas na chave: "api_key": "valor"
  s = s:gsub("(\"[%w_%-]*[Tt][Oo][Kk][Ee][Nn][%w_%-]*\"%s*:%s*\")[^\"]+(\")", "%1[REDACTED]%2")
  s = s:gsub("(\"[%w_%-]*[Ss][Ee][Cc][Rr][Ee][Tt][%w_%-]*\"%s*:%s*\")[^\"]+(\")", "%1[REDACTED]%2")
  s = s:gsub("(\"[%w_%-]*[Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd][%w_%-]*\"%s*:%s*\")[^\"]+(\")", "%1[REDACTED]%2")
  s = s:gsub("(\"[Aa][Pp][Ii]_?[Kk][Ee][Yy]\"%s*:%s*\")[^\"]+(\")", "%1[REDACTED]%2")
  return s
end

function M.truncate(value, max_bytes, suffix)
  local limit = max_bytes or DEFAULT_MAX_BYTES
  local s = tostring(value or "")
  if #s <= limit then return s end
  return utf8_safe_cut(s, limit) .. (suffix or "\n… [truncado]")
end

function M.mask_and_truncate(value, max_bytes, suffix)
  -- Sempre mascara ANTES de cortar, para não sobrar pedaço de token na fronteira.
  return M.truncate(M.mask(value), max_bytes, suffix)
end

return M
