-- tools/todo/store.lua — Persistência da lista de tarefas por sessão.
-- Grava em JSON ao lado do transcript da sessão, com escrita atômica (tmp + rename).
local json   = require("json")
local common = require("session.store.common")

local M = {}

-- Reutiliza a validação do store (Issue #383): nunca montar caminho fora de
-- SESSIONS_DIR com um session_id não confiável.
local function path_for(session_id)
  if not common.is_valid_session_id(session_id) then
    return nil, "session_id inválido"
  end
  local name = session_id:gsub(":", "-")
  return common.SESSIONS_DIR .. "/" .. name .. ".todos.json"
end

-- Salva a lista completa de todos para a sessão. Retorna true ou false+erro.
function M.save(session_id, todos)
  if not session_id or session_id == "" then
    return false, "session_id ausente"
  end

  local ok_enc, encoded = pcall(json.encode, todos)
  if not ok_enc then
    return false, "falha ao serializar: " .. tostring(encoded)
  end

  local final_path, err = path_for(session_id)
  if not final_path then return false, err end
  local tmp_path = final_path .. ".tmp"

  -- Recusar symlink pré-plantado no temporário (mesma linha do writer/index).
  local check = io.popen("test ! -L " .. string.format("%q", tmp_path) .. " && echo ok")
  local check_out = check and check:read("*l") or nil
  if check then check:close() end
  if check_out ~= "ok" then
    return false, "caminho temporário inválido ou symlink não permitido"
  end
  os.remove(tmp_path)

  local f = io.open(tmp_path, "w")
  if not f then
    return false, "não foi possível abrir arquivo temporário"
  end
  f:write(encoded)
  f:close()

  local renamed, rename_err = os.rename(tmp_path, final_path)
  if not renamed then
    return false, "falha no rename atômico: " .. tostring(rename_err)
  end
  return true
end

-- Carrega a lista de todos da sessão. Retorna {} se não existir ou estiver corrompida.
function M.load(session_id)
  if not session_id or session_id == "" then return {} end

  local path = path_for(session_id)
  if not path then return {} end -- ID inválido: sem leitura fora de SESSIONS_DIR

  local f = io.open(path, "r")
  if not f then return {} end
  local content = f:read("*a")
  f:close()

  local ok_dec, decoded = pcall(json.decode, content)
  if not ok_dec or type(decoded) ~= "table" then return {} end
  return decoded
end

-- Remove o arquivo de todos da sessão (chamado quando a lista é concluída).
function M.delete(session_id)
  if not session_id or session_id == "" then return false end
  local path = path_for(session_id)
  if not path then return false end
  local ok = os.remove(path)
  return ok == true
end

return M
