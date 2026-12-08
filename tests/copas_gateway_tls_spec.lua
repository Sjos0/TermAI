package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local dependencies = require("agent.gateway.dependencies")
local ok, loaded = dependencies.load()
if not ok then
  print("copas_gateway_tls_spec: SKIP (missing " .. tostring(loaded.module) .. ")")
  return
end
local copas, socket = loaded.copas, loaded.socket
local server = require("agent.gateway.http_server")
local random = require("agent.gateway.crypto").random_token
local suffix = assert(random(8))
local directory = "/tmp/termai-gateway-tls-" .. suffix
local cert, key = directory .. "/cert.pem", directory .. "/key.pem"
local request_path, response_path, error_path = directory .. "/request.txt", directory .. "/response.txt", directory .. "/client.err"
local function quote(value) return "'" .. value:gsub("'", "'\\''") .. "'" end
local function run(command)
  local ok, _, code = os.execute(command)
  assert(ok == true or code == 0, "command failed: " .. command)
end
run("mkdir -p " .. quote(directory))
run("openssl req -x509 -newkey rsa:2048 -nodes -keyout " .. quote(key)
  .. " -out " .. quote(cert) .. " -subj '/CN=localhost' -days 1 >/dev/null 2>&1")
local listener = assert(socket.bind("127.0.0.1", 0))
local _, port = listener:getsockname()
local tls = assert(server.tls_options({ host = "0.0.0.0", cert = cert, key = key }))
local state = { complete = false, response = "" }
copas.addserver(listener, copas.handler(function(client)
  client:settimeout(5)
  local line = assert(client:receive("*l"))
  assert(line == "GET /health HTTP/1.1", "TLS listener receives the expected HTTP request")
  repeat line = assert(client:receive("*l")) until line == ""
  assert(client:send("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"))
  client:close()
end, tls))
local request_file = assert(io.open(request_path, "wb"))
request_file:write("GET /health HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
request_file:close()
run("openssl s_client -connect 127.0.0.1:" .. tostring(port) .. " -servername localhost -quiet < "
  .. quote(request_path) .. " > " .. quote(response_path) .. " 2> " .. quote(error_path) .. " &")
copas.addthread(function()
  local deadline = socket.gettime() + 10
  while socket.gettime() < deadline do
    local file = io.open(response_path, "rb")
    if file then state.response = file:read("*a") or ""; file:close() end
    if state.response:find("HTTP/1.1 200 OK", 1, true) then state.complete = true; break end
    copas.sleep(0.05)
  end
  copas.removeserver(listener)
  listener:close()
end)
copas.loop()
for _, path in ipairs({ cert, key, request_path, response_path, error_path }) do os.remove(path) end
os.remove(directory)
assert(state.complete, "TLS handshake and HTTP exchange complete: " .. state.response)
print("copas_gateway_tls_spec: OK")
