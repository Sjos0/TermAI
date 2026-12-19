-- CLI do Remote Control Gateway: execução em foreground e pareamento local.
local function usage()
  io.write([[
Uso:
  TermAI gateway start [opções]
  TermAI gateway device list
  TermAI gateway device revoke <device-id> --confirm

Opções:
  --host HOST          Endereço de bind (padrão: 127.0.0.1)
  --port PORT          Porta TCP (padrão: 8765)
  --tls-cert ARQUIVO   Certificado PEM (obrigatório para bind externo)
  --tls-key ARQUIVO    Chave privada PEM (obrigatória para bind externo)
  --pair               Gera um código de pareamento de uso único (5 minutos)
  --device-name NOME   Nome atribuído ao dispositivo pareado
  --allow-model-change Concede models:write ao dispositivo pareado (elevado)
  --help               Exibe esta ajuda

Gerenciamento local:
  device list          Lista dispositivos pareados sem exibir credenciais
  device revoke ID     Revoga o dispositivo (exige --confirm)

Segurança:
  - O Gateway inicia em foreground; não instala daemon nem autostart.
  - Bind externo exige TLS. O padrão é somente loopback.
  - O código de pareamento é exibido uma vez e trocado por um token no app.
]])
end

local function fail(message)
  io.stderr:write("[GATEWAY] " .. tostring(message) .. "\n")
  os.exit(1)
end

local args = arg or {}
local action = args[2]
if not action or action == "--help" or action == "help" then usage(); return end
if action == "device" then
  local operation = args[3]
  local dependencies = require("agent.gateway.dependencies")
  local loaded, dependency_error = dependencies.load_crypto()
  if not loaded then fail(dependency_error.code .. ": " .. tostring(dependency_error.module)) end
  local store = require("agent.gateway.store")
  if operation == "list" then
    local devices, err = store.list_devices()
    if not devices then fail(err and err.code or "Não foi possível listar dispositivos.") end
    if #devices == 0 then io.write("Nenhum dispositivo pareado.\n"); return end
    for _, device in ipairs(devices) do
      io.write(string.format("%s  %-24s  scopes=%s  %s\n",
        tostring(device.id), tostring(device.name):sub(1, 24),
        table.concat(device.scopes or {}, ","), device.revokedAt and "revoked" or "active"))
    end
    return
  elseif operation == "revoke" then
    local device_id = args[4]
    if not device_id or args[5] ~= "--confirm" then
      fail("Revogação exige: TermAI gateway device revoke <device-id> --confirm")
    end
    local revoked, err = store.revoke(device_id)
    if not revoked then fail(err and err.code or "device_revoke_failed") end
    io.write("Dispositivo revogado: " .. device_id .. "\n")
    return
  end
  usage()
  fail("Ação de device desconhecida.")
end
if action ~= "start" then
  usage()
  fail("Ação desconhecida: " .. tostring(action))
end

local opts = { host = "127.0.0.1", port = 8765 }
local index = 3
while index <= #args do
  local flag = args[index]
  if flag == "--pair" then
    opts.pair = true
    index = index + 1
  elseif flag == "--allow-model-change" then
    opts.scopes = { "sessions:read", "messages:write", "events:read", "approvals:decide", "models:write" }
    index = index + 1
  elseif flag == "--host" or flag == "--port" or flag == "--tls-cert"
    or flag == "--tls-key" or flag == "--device-name" then
    local value = args[index + 1]
    if not value or value:sub(1, 2) == "--" then fail("Valor ausente para " .. flag) end
    if flag == "--host" then opts.host = value
    elseif flag == "--port" then opts.port = tonumber(value)
    elseif flag == "--tls-cert" then opts.cert = value
    elseif flag == "--tls-key" then opts.key = value
    else opts.device_name = value end
    index = index + 2
  elseif flag == "--help" then usage(); return
  else fail("Opção desconhecida: " .. tostring(flag)) end
end

if opts.scopes and not opts.pair then fail("--allow-model-change exige --pair") end
if not opts.port or opts.port % 1 ~= 0 or opts.port < 1 or opts.port > 65535 then
  fail("Porta inválida; informe um número entre 1 e 65535.")
end
if (opts.cert and not opts.key) or (opts.key and not opts.cert) then
  fail("--tls-cert e --tls-key devem ser informados juntos.")
end

local ok, result, err = pcall(function()
  return require("agent.gateway.http_server").start(opts)
end)
if not ok then fail(result) end
if not result then
  local detail = type(err) == "table" and (err.code .. (err.detail and (": " .. err.detail) or ""))
    or tostring(err)
  fail(detail)
end
