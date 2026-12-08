local HOME = os.getenv("HOME") or "/data/data/com.termux/files/home"
local BASE = HOME .. "/TermAI"

local function get_version()
  local f = io.open(BASE .. "/VERSION", "r")
  if f then
    local v = f:read("*a"):match("^%s*(.-)%s*$")
    f:close()
    return v
  end
  return "dev"
end

local version = get_version()

io.write("\n")
io.write("\27[1m\27[38;5;39m  TermAI\27[0m\27[38;5;245m v" .. version .. "\27[0m\n")
io.write("\27[38;5;245m  Agente autônomo de terminal para Termux\27[0m\n")
io.write("\n")
io.write("\27[1m  Uso:\27[0m\n")
io.write("    TermAI <comando>\n")
io.write("\n")
io.write("\27[1m  Comandos:\27[0m\n")
io.write("    \27[38;5;114mtui\27[0m        Inicia a interface interativa (chat com IA)\n")
io.write("    \27[38;5;114mconfig\27[0m     Configurações (timeout, hooks, modelos...)\n")
io.write("    \27[38;5;114mstatus\27[0m     Mostra status do sistema e configuração\n")
io.write("    \27[38;5;114mmodels\27[0m     Gerencia modelos e provedores de IA\n")
io.write("    \27[38;5;114mupdate\27[0m     Atualiza o TermAI a partir do GitHub (origin/main)\n")
io.write("    \27[38;5;114mskills\27[0m     Instala e gerencia skills do agente\n")
io.write("    \27[38;5;114mnpx\27[0m        Alias de skills (instalador de skills)\n")
io.write("    \27[38;5;114mrestart\27[0m    Solicita restart do processo TermAI\n")
io.write("    \27[38;5;114mhelp\27[0m       Mostra esta mensagem\n")
io.write("\n")
io.write("\27[1m  Exemplos:\27[0m\n")
io.write("    TermAI tui          \27[90m# inicia o chat\27[0m\n")
io.write("    TermAI config       \27[90m# abre configurações\27[0m\n")
io.write("    TermAI status       \27[90m# verifica config\27[0m\n")
io.write("    TermAI models       \27[90m# gerencia modelos\27[0m\n")
io.write("    TermAI run          \27[90m# execução não interativa para automação\27[0m\n")
io.write("    TermAI gateway start --pair  \27[90m# inicia o Gateway e exibe código de pareamento\27[0m\n")
io.write("    TermAI cron         lista/executa jobs e consulta histórico" .. string.char(10))
io.write("    TermAI update       \27[90m# sincroniza com origin/main\27[0m\n")
io.write("    TermAI skills       \27[90m# gerencia skills\27[0m\n")
io.write("    TermAI npx          \27[90m# alias de skills\27[0m\n")
io.write("    TermAI restart      \27[90m# solicita restart\27[0m\n")
io.write("\n")
