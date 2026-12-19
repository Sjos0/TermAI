-- Fachada do transporte HTTP assíncrono opcional usado pelo Gateway.
local request = require("agent.api.copas_http.request")
local tls = require("agent.api.copas_http.tls")
return { request = request.execute, hostname_matches = tls.hostname_matches }
