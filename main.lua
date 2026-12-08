-- TermAI — CLI entry point
local HOME = os.getenv("HOME") or "/data/data/com.termux/files/home"
local BASE = HOME .. "/TermAI"

package.path = BASE .. "/?.lua;" .. BASE .. "/lib/?.lua;"
            .. BASE .. "/?/init.lua;"
            .. BASE .. "/?.lua;"
            .. package.path

local arg_cmd = arg and arg[1] or nil

local function show_banner()
  local ok, banner = pcall(require, "ui.banner")
  local text = ok and banner.render(BASE .. "/assets/banner.txt") or nil
  if text then io.write(text .. "\27[0m\n") end
end

local commands = {
  tui     = BASE .. "/commands/tui.lua",
  status  = BASE .. "/commands/status.lua",
  models  = BASE .. "/commands/models.lua",
  run     = BASE .. "/commands/run.lua",
  gateway = BASE .. "/commands/gateway.lua",
  cron    = BASE .. "/commands/cron.lua",
  restart = BASE .. "/commands/restart.lua",
  config  = BASE .. "/commands/config_cli.lua",
  update  = BASE .. "/commands/update.lua",
  npx     = BASE .. "/tools/skills/skills_installer/cli.lua",
  skills  = BASE .. "/tools/skills/skills_installer/cli.lua",
}

-- Sem argumento: banner + lista de comandos CLI
if not arg_cmd or arg_cmd == "" then
  show_banner()
  local W = "\27[1m"; local R = "\27[0m"
  local G = "\27[38;5;114m"; local D = "\27[2m"; local C = "\27[38;5;80m"
  io.write(C .. "  Comandos disponíveis:\n\n" .. R)
  io.write("  " .. W .. "TermAI" .. R
    .. "             " .. D .. "Exibe este menu\n" .. R)
  io.write("  " .. W .. "TermAI tui" .. R
    .. "          " .. D .. "Inicia o agente interativo\n" .. R)
  io.write("  " .. W .. "TermAI config" .. R
    .. "       " .. D .. "Configurações (timeout, hooks, modelos...)\n" .. R)
  io.write("  " .. W .. "TermAI models" .. R
    .. "       " .. D .. "Gerenciar provedores e modelos de IA\n" .. R)
  io.write("  " .. W .. "TermAI run" .. R
    .. "          " .. D .. "Executa uma tarefa sem abrir a TUI\n" .. R)
  io.write("  " .. W .. "TermAI gateway" .. R
    .. "      " .. D .. "Inicia o Remote Control Gateway para clientes remotos\n" .. R)
  io.write("  " .. W .. "TermAI cron" .. R
    .. "         " .. D .. "Lista, executa e consulta o histórico de jobs\n" .. R)
  io.write("  " .. W .. "TermAI status" .. R
    .. "       " .. D .. "Status da sessão ativa\n" .. R)
  io.write("  " .. W .. "TermAI update" .. R
    .. "       " .. D .. "Atualiza o TermAI a partir do GitHub (origin/main)\n" .. R)
  io.write("  " .. W .. "TermAI skills" .. R
    .. "       " .. D .. "Instala e gerencia skills do agente\n" .. R)
  io.write("  " .. W .. "TermAI npx" .. R
    .. "         " .. D .. "Alias de skills (instalador de skills)\n" .. R)
  io.write("  " .. W .. "TermAI restart" .. R
    .. "      " .. D .. "Solicita restart do processo TermAI\n" .. R)
  io.write("  " .. W .. "TermAI help" .. R
    .. "         " .. D .. "Ajuda detalhada\n" .. R)
  io.write("\n")
  return
end

-- Help: banner + help detalhado
if arg_cmd == "help" or arg_cmd == "--help" or arg_cmd == "-h" then
  show_banner()
  dofile(BASE .. "/commands/help.lua")
  return
end

-- Banner antes de qualquer comando externo (não na TUI que tem o seu)
if arg_cmd ~= "tui" then
  show_banner()
end

local cmd_path = commands[arg_cmd]
if cmd_path then
  if arg_cmd == "npx" or arg_cmd == "skills" then
    local mod = dofile(cmd_path)
    if mod and mod.run then mod.run(arg) end
  else
    dofile(cmd_path)
  end
else
  io.write("\27[31m[ERRO]\27[0m Comando desconhecido: '" .. arg_cmd .. "'\n")
  io.write("Use \27[1mTermAI\27[0m para ver os comandos disponíveis.\n")
  os.exit(1)
end
