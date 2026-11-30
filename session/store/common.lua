-- session/store/common.lua — Constantes e auxiliares de caminho compartilhados.
-- Segurança (Issue #383): todo caminho de transcript é resolvido AQUI, no núcleo
-- do store, e não apenas no handler da tool. Assim qualquer chamador (reader,
-- writer, orphan_scan, tools) herda a mesma defesa — defesa em profundidade.
local M = {}

local HOME = os.getenv("HOME") or "/data/data/com.termux/files/home"
M.SESSIONS_DIR = HOME .. "/.TermAI/agents/main/sessions"

-- Nome máximo de arquivo (margem confortável abaixo do limite comum de 255).
local MAX_ID_LEN = 200

-- ID legítimo: "TUI:main:<hex>" (session/generate.lua). ':' é normalizado para
-- '-' no nome de arquivo. Tudo o que não seja [A-Za-z0-9._-] após a
-- normalização é rejeitado: a whitelist de caracteres elimina traversal,
-- separadores alternativos ('\\'), null bytes, Unicode homoglyph e encoding
-- tricks de uma só vez — não há como o nome escapar de SESSIONS_DIR.
local SAFE_NAME_PATTERN = "^[%w%.%-]+$"

-- Mensagens de erro genéricas: não ecoam o ID (evita vazar caminhos internos).
local ERR_INVALID = "ID de sessão inválido."

-- Valida um session_id e devolve o nome de arquivo seguro, ou nil + motivo.
-- O nome retornado já tem ':' normalizado para '-' e é composto apenas por
-- caracteres da whitelist — pronto para ser concatenado a SESSIONS_DIR.
function M.safe_filename(session_id)
  if type(session_id) ~= "string" or session_id == "" then
    return nil, ERR_INVALID
  end
  -- Null bytes e caracteres de controle podem enganar APIs de arquivo do SO.
  -- (%z não existe em Lua 5.4, por isso o match literal do null byte.)
  if session_id:find("\0", 1, true) or session_id:find("[%c]") then
    return nil, ERR_INVALID
  end
  -- Traversal explícito e caminhos absolutos/relativos: barras de qualquer tipo
  -- são proibidas (o ID legítimo nunca as contém; ':' vira '-', não '/').
  if session_id:find("/", 1, true)
    or session_id:find("\\", 1, true)
    or session_id:find("..", 1, true) then
    return nil, ERR_INVALID
  end
  if #session_id > MAX_ID_LEN then
    return nil, ERR_INVALID
  end
  local name = session_id:gsub(":", "-")
  if not name:match(SAFE_NAME_PATTERN) then
    return nil, ERR_INVALID
  end
  -- Defesa final: mesmo com a whitelist, confere por normalização canônica que
  -- o caminho resolvido permanece dentro de SESSIONS_DIR (prefix check).
  local path = M.SESSIONS_DIR .. "/" .. name .. ".jsonl"
  local canonical = path:gsub("/%./", "/")
  if canonical:sub(1, #M.SESSIONS_DIR + 1) ~= M.SESSIONS_DIR .. "/"
    or canonical:find("%.%.") then
    return nil, ERR_INVALID
  end
  return name
end

-- Caminho do transcript. Retorna nil + mensagem em IDs inválidos — os
-- chamadores tratam nil como erro controlado (não como "arquivo inexistente").
function M.jsonl_path(session_id)
  local name, err = M.safe_filename(session_id)
  if not name then return nil, err end
  return M.SESSIONS_DIR .. "/" .. name .. ".jsonl"
end

return M
