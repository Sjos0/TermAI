local M = {}

-- Hash curto para gerar identidades portáveis quando /dev/urandom não existe.
local function hash32(value, seed)
  local hash = seed
  for index = 1, #value do
    hash = (hash * 16777619 + value:byte(index)) % 4294967296
  end
  return string.format("%08x", hash)
end

local fallback_seeded = false
local function seed_fallback()
  local temp = os.tmpname() or tostring({})
  os.remove(temp)
  local material = temp .. tostring(os.time()) .. tostring(os.clock()) .. tostring({})
  local seed = tonumber(hash32(material, 2166136261), 16) or os.time()
  math.randomseed(seed)
  fallback_seeded = true
end

-- Gera N bytes aleatórios em hex (fallback portável, sem dependência externa).
local function hex_random(n)
  local f = io.open("/dev/urandom", "rb")
  if f then
    local b = f:read(n)
    f:close()
    if b and #b == n then
      local parts = {}
      for i = 1, n do
        parts[#parts + 1] = string.format("%02x", b:byte(i))
      end
      return table.concat(parts)
    end
  end
  if not fallback_seeded then seed_fallback() end
  local chars = "0123456789abcdef"
  local r = ""
  for _ = 1, n * 2 do
    local i = math.random(1, 16)
    r = r .. chars:sub(i, i)
  end
  return r
end

-- Session ID: "TUI:main:a3f9c2" (6 hex chars)
function M.id()
  return "TUI:main:" .. hex_random(3)
end

-- Session key (fixo para TUI local — equivale ao routing key do OpenClaw)
function M.key()
  return "TUI:main"
end

-- Identidade longa por processo para separar journals sem lock compartilhado.
function M.writer_id()
  local file = io.open("/dev/urandom", "rb")
  if file then
    local bytes = file:read(16)
    file:close()
    if bytes and #bytes == 16 then
      local parts = {}
      for index = 1, 16 do parts[index] = string.format("%02x", bytes:byte(index)) end
      return table.concat(parts)
    end
  end
  local temp = os.tmpname() or tostring({})
  os.remove(temp)
  local material = temp .. "|" .. tostring(os.time()) .. "|" .. tostring(os.clock()) .. "|" .. tostring({})
  return hash32(material, 2166136261)
    .. hash32(material .. "|1", 2246822519)
    .. hash32(material .. "|2", 3266489917)
    .. hash32(material .. "|3", 668265263)
end

-- Entry ID para entradas no transcript (8 hex chars)
function M.entry_id()
  return hex_random(4)
end

-- "TUI:main:a3f9c2" → "TUI-main-a3f9c2.jsonl"
function M.filename(id)
  return (id:gsub(":", "-")) .. ".jsonl"
end

return M
