-- index_io.lua — Projeção do índice a partir de eventos e snapshots imutáveis.
local json = require("json")
local common = require("session.store.common")
local journal = require("session.store.journal")
local M = {}

local function empty_index()
  return {active = nil, sessions = {}, deleted_sessions = {}}
end

local function find_session(data, id)
  for _, session in ipairs(data.sessions) do
    if session.id == id then return session end
  end
end

local function signature(name, raw)
  local hash = 2166136261
  for index = 1, #raw do
    hash = (hash * 16777619 + raw:byte(index)) % 4294967296
  end
  return name .. ":" .. tostring(#raw) .. ":" .. tostring(hash)
end

local function read_legacy()
  for _, name in ipairs({"sessions.json", "index.json"}) do
    local path = common.join(common.SESSIONS_DIR, name)
    if common.is_symlink(path) then
      return nil, nil, "arquivo do índice inválido ou symlink não permitido"
    end
    local file = io.open(path, "r")
    if file then
      local raw = file:read("*a")
      file:close()
      local ok, data = pcall(json.decode, raw)
      local legacy_signature = signature(name, raw)
      if not ok or type(data) ~= "table" then
        return nil, legacy_signature, "não foi possível decodificar o índice legado"
      end
      data.sessions = type(data.sessions) == "table" and data.sessions or {}
      data.deleted_sessions = type(data.deleted_sessions) == "table" and data.deleted_sessions or {}
      return data, legacy_signature
    end
  end
  return empty_index(), "missing"
end

local function apply_event(data, event)
  data.deleted_sessions = data.deleted_sessions or {}
  if event.type == "session_created" then
    local incoming = event.session
    if not incoming or not incoming.id or data.deleted_sessions[incoming.id]
        or find_session(data, incoming.id) then return end
    data.sessions[#data.sessions + 1] = incoming
    return
  end
  if event.type == "session_patch" then
    local session = find_session(data, event.session_id)
    if not session or data.deleted_sessions[event.session_id] then return end
    for key, delta in pairs(event.increments or {}) do
      session[key] = (session[key] or 0) + delta
    end
    for _, key in ipairs(event.remove or {}) do session[key] = nil end
    for key, value in pairs(event.patch or {}) do session[key] = value end
    return
  end
  if event.type == "session_deleted" then
    local id = event.session_id
    data.deleted_sessions[id] = event.timestamp or event.event_time or true
    for i = #data.sessions, 1, -1 do
      if data.sessions[i].id == id then table.remove(data.sessions, i) end
    end
    if data.active == id then
      data.active = data.sessions[#data.sessions] and data.sessions[#data.sessions].id or nil
    end
    return
  end
  if event.type == "active_changed" and not data.deleted_sessions[event.session_id]
      and find_session(data, event.session_id) then
    data.active = event.session_id
  end
end

function M.ensure_dir()
  local ok, err = common.ensure_directory(common.SESSIONS_DIR)
  if not ok then return false, err or "diretório de sessões indisponível" end
  ok, err = common.ensure_directory(common.index_journal_dir())
  if not ok then return false, err or "diretório de journal indisponível" end
  return common.ensure_directory(common.index_snapshot_dir())
end

function M.append_event(event)
  local ready, directory_error = M.ensure_dir()
  if not ready then return false, directory_error or "diretório de sessões indisponível" end
  local ok, event_id, sequence = journal.append(common.index_journal_dir(), event)
  if not ok then return false, event_id end
  if sequence % 64 == 0 then M.load() end
  return true, event_id
end

function M.load()
  local ready, directory_error = M.ensure_dir()
  if not ready then return nil, directory_error or "diretório de sessões indisponível" end
  local legacy, legacy_signature, legacy_error = read_legacy()
  local snapshot, has_snapshots = journal.read_best_snapshot(
    common.index_snapshot_dir(), legacy_signature)
  local snapshot_invalidated = has_snapshots and not snapshot and legacy_signature ~= "missing"
  if not snapshot and not legacy then return nil, legacy_error end
  local data = snapshot and snapshot.index or legacy
  local frontier = snapshot and snapshot.frontier or {}
  data.sessions = type(data.sessions) == "table" and data.sessions or {}
  data.deleted_sessions = type(data.deleted_sessions) == "table" and data.deleted_sessions or {}
  local events, current_frontier = journal.read(common.index_journal_dir())
  for _, event in ipairs(events) do
    if event.sequence > (frontier[event.writer_id] or 0) then apply_event(data, event) end
  end
  if data.active and data.deleted_sessions[data.active] then data.active = nil end
  local events_since_snapshot = 0
  for _, event in ipairs(events) do
    if event.sequence > (frontier[event.writer_id] or 0) then
      events_since_snapshot = events_since_snapshot + 1
    end
  end
  if snapshot_invalidated or events_since_snapshot >= 64 then
    journal.write_snapshot(common.index_snapshot_dir(), {
      index = data, legacy_signature = legacy_signature,
    }, current_frontier)
  end
  return data
end

return M
