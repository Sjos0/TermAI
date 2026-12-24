-- agent_routes.lua — Rotas do gateway para listar agentes e ler/gravar arquivos permitidos.
local request = require("agent.gateway.http.request")
local response = require("agent.gateway.http.response")
local auth = require("agent.gateway.http.auth")
local identity = require("agent.runtime.agent_identity")
local M = {}

local function valid_agent_id(id)
  return type(id) == "string" and (id == "main" or id:match("^[a-z0-9_%-]+$") ~= nil)
end

local function match(path, method)
  if path == "/agents" then return "list", nil, nil, "sessions:read" end
  local aid, fname = path:match("^/agents/([^/]+)/files/([^/]+)$")
  if aid and fname and valid_agent_id(aid) then
    local scope = (method == "PUT" or method == "POST") and "messages:write" or "sessions:read"
    return "file", aid, fname, scope
  end
end

function M.dispatch(conn, req, modules, ctx)
  local kind, aid, fname, scope = match(req.path, req.method)
  if not kind then return false end
  local device, auth_error = auth.authenticate(req, modules.store, scope)
  if not device then
    response.send_error(conn, modules.json, auth_error == "insufficient_scope" and 403 or 401, auth_error)
    return true
  end
  local json = modules.json
  local cfg = ctx and ctx.cfg or nil
  if kind == "list" then
    if req.method ~= "GET" then response.send_error(conn, json, 405, "method_not_allowed"); return true end
    local agents = {}
    for _, a in ipairs(identity.list_agents(cfg)) do
      agents[#agents + 1] = { id = a.id, name = a.name, workspace = a.workspace_rel }
    end
    response.send_response(conn, json, 200, { agents = agents })
    return true
  end
  if req.method == "GET" then
    local data, err = identity.read_file(aid, fname, cfg)
    if not data then
      local code = err.code == "invalid_file" and 400 or 404
      response.send_error(conn, json, code, err.code)
    else
      response.send_response(conn, json, 200, data)
    end
    return true
  elseif req.method == "PUT" or req.method == "POST" then
    local value, perr = request.parse_json_body(json, req)
    if not value then
      response.send_error(conn, json, perr == "unsupported_media_type" and 415 or 400, perr); return true
    end
    local saved, err = identity.write_file(aid, fname, value.content, value.revision, cfg)
    if not saved then
      if err.code == "revision_conflict" then
        response.send_response(conn, json, 409, {
          error = { code = "revision_conflict" },
          current_revision = err.current_revision,
          current_content = err.current_content,
        })
      else
        local status = (err.code == "agent_not_found") and 404 or 400
        response.send_error(conn, json, status, err.code)
      end
    else
      response.send_response(conn, json, 200, saved)
    end
    return true
  end
  response.send_error(conn, json, 405, "method_not_allowed")
  return true
end

return M
