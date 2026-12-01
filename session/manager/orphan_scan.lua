-- orphan_scan.lua — Recuperação automática de sessões órfãs no boot.
-- Uma sessão órfã é um arquivo .jsonl presente no SESSIONS_DIR que não tem
-- entrada correspondente no índice (sessions.json). Ocorre quando backups
-- são restaurados sem o índice, ou quando o índice é regenerado do zero.
-- O scan extrai metadados (msg_count, tokens, timestamps) do próprio
-- conteúdo do arquivo e registra a sessão no índice em memória + disco.
local state  = require("session.manager.state")
local store  = require("session.store")
local common = require("session.store.common")
local M = {}

-- Metadados são extraídos da projeção, que combina legado e journal.
local function extract_meta(session_id)
  local entries = store.read_entries(session_id)
  if not entries or #entries == 0 then return nil end
  local meta = {
    key = nil, created_at = nil, last_activity = nil,
    first_msg_ts = nil, msg_count = 0, total_tokens = 0,
  }
  for _, entry in ipairs(entries) do
    if entry.type == "session" then
      meta.key = meta.key or entry.key
      meta.created_at = meta.created_at or entry.timestamp
    elseif entry.type == "message" then
      meta.msg_count = meta.msg_count + 1
      if entry.timestamp then
        meta.first_msg_ts = meta.first_msg_ts or entry.timestamp
        meta.last_activity = entry.timestamp
      end
      if entry.tokens and entry.tokens > 0 then meta.total_tokens = entry.tokens end
    elseif entry.type == "session_tokens" and entry.tokens and entry.tokens > 0 then
      meta.total_tokens = entry.tokens
    end
  end
  return meta
end

-- ── Scan principal: registra órfãs no índice ────────────────────────────────
-- Retorna a quantidade de sessões recuperadas (0 = nada a fazer, sem I/O extra).
local function scan()
  local known = {}
  local deleted = state._index.deleted_sessions or {}
  for _, s in ipairs(state._index.sessions) do
    known[s.id] = true
  end

  local files, files_error = store.list_transcript_files()
  if not files then return nil, files_error or "não foi possível listar os arquivos de sessão" end
  local recovered = 0
  for _, fname in ipairs(files) do
    -- O writer já retorna IDs decodificados dos shards e dos JSONL legados.
    local sid = fname
    if not known[sid] and not deleted[sid] then
      local meta = extract_meta(sid)
      if meta then
        state._index.sessions[#state._index.sessions + 1] = {
          id               = sid,
          key              = meta.key or ("orphan_" .. fname),
          created_at       = meta.created_at or meta.first_msg_ts or "",
          updated_at       = meta.last_activity or meta.created_at or "",
          last_activity    = meta.last_activity or meta.created_at or "",
          last_reset       = nil,
          msg_count        = meta.msg_count,
          total_tokens     = meta.total_tokens,
          compaction_count = 0,
          model            = nil,
        }
        recovered = recovered + 1
      end
    end
  end

  if recovered > 0 then
    local saved, save_error = store.save_index(state._index)
    if not saved then return nil, save_error or "não foi possível salvar o índice recuperado" end
  end
  return recovered
end

M.scan = scan
return M
