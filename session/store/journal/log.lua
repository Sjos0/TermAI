-- journal/log.lua — Logs imutáveis por escritor; nenhum processo compartilha descritor.
local json = require("json")
local common = require("session.store.common")
local generate = require("session.generate")
local M = {}
local handles, sequences, path_writer_ids, observed_lamport = {}, {}, {}, {}

local function valid_event(event)
  if type(event.writer_id) ~= "string" or #event.writer_id == 0
      or #event.writer_id > 128 or not event.writer_id:match("^[%w_-]+$") then
    return false
  end
  if type(event.sequence) ~= "number" or event.sequence < 1
      or event.sequence % 1 ~= 0 then return false end
  if event.lamport ~= nil and (type(event.lamport) ~= "number"
      or event.lamport < 0 or event.lamport % 1 ~= 0) then return false end
  if event.event_time ~= nil and type(event.event_time) ~= "string" then return false end
  return true
end

local function writer_path(directory)
  local writer_id = path_writer_ids[directory]
  local path = writer_id and common.join(directory, "writer-" .. writer_id .. ".jsonl") or nil
  if path and handles[path] then return path, writer_id end
  if not common.ensure_directory(directory) then return nil end
  if not writer_id then
    for _ = 1, 4 do
      local candidate = generate.writer_id()
      local candidate_path = common.join(directory, "writer-" .. candidate .. ".jsonl")
      if not common.is_symlink(candidate_path) then
        local existing = io.open(candidate_path, "r")
        if not existing then
          writer_id = candidate
          path_writer_ids[directory] = candidate
          break
        end
        existing:close()
      end
    end
    if not writer_id then return nil end
  end
  path = common.join(directory, "writer-" .. writer_id .. ".jsonl")
  if not handles[path] then
    if common.is_symlink(path) then return nil end
    local file = io.open(path, "a")
    if not file then return nil end
    handles[path] = file
    sequences[path] = sequences[path] or 0
  end
  return path, writer_id
end

function M.append(directory, entry)
  if type(entry) ~= "table" then return false, "evento inválido" end
  local path, writer_id = writer_path(directory)
  if not path then return false, "não foi possível abrir o journal do escritor" end
  local file = handles[path]
  local sequence = sequences[path] + 1
  entry.writer_id = writer_id
  entry.sequence = sequence
  entry.event_id = writer_id .. ":" .. tostring(sequence)
  entry.lamport = (observed_lamport[directory] or 0) + 1
  observed_lamport[directory] = entry.lamport
  entry.event_time = os.date("!%Y-%m-%dT%H:%M:%S")
  local ok, err = pcall(function()
    assert(file:write(json.encode(entry), "\n"))
    assert(file:flush())
  end)
  if not ok then
    pcall(function() file:close() end)
    handles[path], sequences[path] = nil, nil
    path_writer_ids[directory] = nil
    return false, tostring(err)
  end
  sequences[path] = sequence
  return true, entry.event_id, sequence
end

function M.close_all()
  for path, file in pairs(handles) do
    pcall(function() file:flush(); file:close() end)
    handles[path] = nil
  end
end

function M.read(directory)
  local events, frontier = {}, {}
  if common.path_has_symlink(directory) then return events, frontier end
  for _, name in ipairs(common.list_files(directory)) do
    if name:match("^writer%-.+%.jsonl$") then
      local path = common.join(directory, name)
      local file = not common.path_has_symlink(path) and io.open(path, "r") or nil
      if file then
        for line in file:lines() do
          local ok, event = pcall(json.decode, line)
          if ok and type(event) == "table" and valid_event(event) then
            events[#events + 1] = event
            frontier[event.writer_id] = math.max(frontier[event.writer_id] or 0, event.sequence)
            observed_lamport[directory] = math.max(observed_lamport[directory] or 0, event.lamport or 0)
          end
        end
        file:close()
      end
    end
  end
  table.sort(events, function(a, b)
    if (a.lamport or 0) ~= (b.lamport or 0) then
      return (a.lamport or 0) < (b.lamport or 0)
    end
    if a.event_time ~= b.event_time then return (a.event_time or "") < (b.event_time or "") end
    if a.writer_id ~= b.writer_id then return a.writer_id < b.writer_id end
    return a.sequence < b.sequence
  end)
  return events, frontier
end

return M
