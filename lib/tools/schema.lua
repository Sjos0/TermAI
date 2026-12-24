-- lib/tools/schema.lua — get_schema e get_docs, com filtro de tools desativadas e ordem estável.
local function with_activity_fields(schema)
  if type(schema) ~= "table" then return schema end
  local copy = {}
  for k, v in pairs(schema) do copy[k] = v end
  local props = {}
  if type(schema.properties) == "table" then
    for k, v in pairs(schema.properties) do props[k] = v end
  end
  if not props.activity then
    props.activity = {
      type = "string",
      description = "Frase curta no idioma do usuário descrevendo esta ação (ex.: 'Lendo arquivo').",
    }
  end
  if not props.task_title then
    props.task_title = {
      type = "string",
      description = "Título curto da tarefa do turno (informar apenas na primeira chamada de tool).",
    }
  end
  copy.properties = props
  return copy
end

return function(tools, helpers, json, to_disabled_set)
  --- get_schema([disabled_set])
  function tools.get_schema(disabled)
    local dset = to_disabled_set(disabled)
    local names = {}
    for name, data in pairs(tools.registry) do
      if data.schema and not dset[name] then
        names[#names + 1] = name
      end
    end
    table.sort(names)
    local schema = {}
    for _, name in ipairs(names) do
      local data = tools.registry[name]
      schema[#schema + 1] = {
        type = "function",
        ["function"] = {
          name        = name,
          description = data.desc,
          parameters  = with_activity_fields(data.schema),
        }
      }
    end
    return #schema > 0 and schema or nil
  end

  --- get_docs([disabled_set]) — mesmo filtro do schema, para system prompt / listagens.
  function tools.get_docs(disabled)
    local dset = to_disabled_set(disabled)
    local doc = "FERRAMENTAS NATIVAS DISPONÍVEIS:\n"
    local names = {}
    for name in pairs(tools.registry) do
      if not dset[name] then names[#names + 1] = name end
    end
    table.sort(names)
    for _, name in ipairs(names) do
      local data = tools.registry[name]
      doc = doc .. "- " .. name .. ": " .. data.desc .. "\n"
    end
    return doc
  end
end
