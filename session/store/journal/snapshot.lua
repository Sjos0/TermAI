-- journal/snapshot.lua — Checkpoints imutáveis, versionados e validáveis.
local json = require("json")
local common = require("session.store.common")
local generate = require("session.generate")
local M = {}
local snapshot_sequences = {}

local function valid_frontier(frontier)
  for writer_id, sequence in pairs(frontier) do
    if type(writer_id) ~= "string" or #writer_id == 0 or #writer_id > 128
        or not writer_id:match("^[%w_-]+$")
        or type(sequence) ~= "number" or sequence < 0 or sequence % 1 ~= 0 then
      return false
    end
  end
  return true
end

local function dominates(a, b)
  for writer, sequence in pairs(b or {}) do
    if (a[writer] or 0) < sequence then return false end
  end
  return true
end

local function read_candidates(directory, expected_legacy_signature)
  local candidates, has_snapshots = {}, false
  if common.path_has_symlink(directory) then return candidates, false end
  for _, name in ipairs(common.list_files(directory)) do
    if name:match("^snapshot%-v%d+%-.+%.json$") then
      local path = common.join(directory, name)
      local file = not common.is_symlink(path) and io.open(path, "r") or nil
      if file then
        local raw = file:read("*a")
        file:close()
        local ok, snapshot = pcall(json.decode, raw)
        if ok and type(snapshot) == "table" and snapshot.schema_version == 1
            and type(snapshot.frontier) == "table" and valid_frontier(snapshot.frontier)
            and (type(snapshot.entries) == "table" or type(snapshot.index) == "table")
            and (snapshot.created_at == nil or type(snapshot.created_at) == "string")
            and (snapshot.snapshot_id == nil or type(snapshot.snapshot_id) == "string") then
          has_snapshots = true
          if not expected_legacy_signature or expected_legacy_signature == "missing"
              or snapshot.legacy_signature == expected_legacy_signature then
            candidates[#candidates + 1] = snapshot
          end
        end
      end
    end
  end
  return candidates, has_snapshots
end

local function newer_snapshot(candidate, current)
  local candidate_sequence = tonumber(candidate.snapshot_sequence) or 0
  local current_sequence = tonumber(current.snapshot_sequence) or 0
  if candidate_sequence ~= current_sequence then
    return candidate_sequence > current_sequence
  end
  if candidate.created_at ~= current.created_at then
    return (candidate.created_at or "") > (current.created_at or "")
  end
  return (candidate.snapshot_id or "") > (current.snapshot_id or "")
end

local function next_snapshot_sequence(directory)
  local sequence = snapshot_sequences[directory]
  if not sequence then
    sequence = 0
    for _, snapshot in ipairs(read_candidates(directory)) do
      sequence = math.max(sequence, tonumber(snapshot.snapshot_sequence) or 0)
    end
  end
  sequence = sequence + 1
  snapshot_sequences[directory] = sequence
  return sequence
end

function M.write(directory, payload, frontier)
  if not common.ensure_directory(directory) then return false end
  local id = generate.writer_id()
  local name = "snapshot-v1-" .. os.time() .. "-" .. id .. ".json"
  local final_path = common.join(directory, name)
  local existing = io.open(final_path, "r")
  if existing then existing:close(); return false, "snapshot_id_collision" end
  local temp_path = final_path .. ".tmp"
  if common.is_symlink(temp_path) or common.is_symlink(final_path) then return false end
  payload.schema_version = 1
  payload.snapshot_id = id
  payload.snapshot_sequence = next_snapshot_sequence(directory)
  payload.created_at = os.date("!%Y-%m-%dT%H:%M:%S")
  payload.frontier = frontier or {}
  local file = io.open(temp_path, "w")
  if not file then return false end
  local ok, err = pcall(function()
    assert(file:write(json.encode(payload)))
    assert(file:flush())
  end)
  local closed = file:close()
  if not ok or closed == nil or not os.rename(temp_path, final_path) then
    os.remove(temp_path)
    return false, tostring(err or "falha ao publicar snapshot")
  end
  return true, name
end

function M.read_best(directory, expected_legacy_signature)
  local candidates, has_snapshots = read_candidates(directory, expected_legacy_signature)
  local best
  for _, candidate in ipairs(candidates) do
    if not best then
      best = candidate
    elseif dominates(candidate.frontier, best.frontier) then
      if dominates(best.frontier, candidate.frontier) then
        if newer_snapshot(candidate, best) then best = candidate end
      else
        best = candidate
      end
    elseif not dominates(best.frontier, candidate.frontier) then
      return nil, has_snapshots
    end
  end
  return best, has_snapshots
end

return M
