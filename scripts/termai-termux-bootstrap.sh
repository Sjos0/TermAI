#!/usr/bin/env bash
set -euo pipefail

# Bootstrap seguro do TermAI no Termux (Android).
# Uso:
#   bash scripts/termai-termux-bootstrap.sh
# Variáveis opcionais:
#   TERMAI_DIR          (padrão: $HOME/TermAI)
#   TERMAI_REPO         (padrão: https://github.com/Sjos0/TermAI.git)
#   TERMAI_GATEWAY_PORT (padrão: 8765)
#   TERMAI_DEVICE_NAME  (padrão: Moto G8 Play)

TERMAI_DIR="${TERMAI_DIR:-$HOME/TermAI}"
TERMAI_REPO="${TERMAI_REPO:-https://github.com/Sjos0/TermAI.git}"
TERMAI_GATEWAY_PORT="${TERMAI_GATEWAY_PORT:-8765}"
TERMAI_DEVICE_NAME="${TERMAI_DEVICE_NAME:-Moto G8 Play}"

TUNNEL_PID=""
GATEWAY_PID=""
TUNNEL_LOG=""
WAKELOCK_HELD=0

log() {
  printf '[termai-bootstrap] %s\n' "$*"
}

warn() {
  printf '[termai-bootstrap][aviso] %s\n' "$*" >&2
}

cleanup() {
  local exit_code=$?
  log "Encerrando processos iniciados pelo bootstrap..."
  if [[ -n "$GATEWAY_PID" ]] && kill -0 "$GATEWAY_PID" 2>/dev/null; then
    kill "$GATEWAY_PID" 2>/dev/null || true
    wait "$GATEWAY_PID" 2>/dev/null || true
  fi
  if [[ -n "$TUNNEL_PID" ]] && kill -0 "$TUNNEL_PID" 2>/dev/null; then
    kill "$TUNNEL_PID" 2>/dev/null || true
    wait "$TUNNEL_PID" 2>/dev/null || true
  fi
  if [[ -n "$TUNNEL_LOG" && -f "$TUNNEL_LOG" ]]; then
    rm -f "$TUNNEL_LOG"
  fi
  if [[ "$WAKELOCK_HELD" -eq 1 ]] && command -v termux-wake-unlock >/dev/null 2>&1; then
    termux-wake-unlock || true
  fi
  exit "$exit_code"
}

trap cleanup INT TERM EXIT

if command -v termux-wake-lock >/dev/null 2>&1; then
  log "Ativando termux-wake-lock..."
  termux-wake-lock && WAKELOCK_HELD=1 || warn "Não foi possível ativar wake-lock."
fi

if command -v pkg >/dev/null 2>&1; then
  log "Instalando pacotes base via pkg..."
  pkg update -y
  pkg install -y lua54 git curl luarocks openssl cloudflared clang termux-api
else
  warn "Comando 'pkg' não encontrado (fora do Termux?); pulando instalação de pacotes."
fi

if [[ -d "$TERMAI_DIR/.git" ]]; then
  log "Atualizando repositório em $TERMAI_DIR..."
  git -C "$TERMAI_DIR" pull --ff-only
else
  log "Clonando $TERMAI_REPO em $TERMAI_DIR..."
  git clone --depth 1 "$TERMAI_REPO" "$TERMAI_DIR"
fi

if [[ -f "$TERMAI_DIR/install.sh" ]]; then
  log "Executando install.sh do TermAI..."
  (cd "$TERMAI_DIR" && bash install.sh)
else
  warn "install.sh não encontrado em $TERMAI_DIR."
fi

install_rock_if_missing() {
  local rock="$1"
  if luarocks show "$rock" >/dev/null 2>&1; then
    log "LuaRock '$rock' já instalado."
  else
    log "Instalando LuaRock '$rock'..."
    luarocks install "$rock"
  fi
}

if command -v luarocks >/dev/null 2>&1; then
  install_rock_if_missing copas
  install_rock_if_missing luasec
  install_rock_if_missing luaossl
else
  warn "Comando 'luarocks' não encontrado; verifique a instalação do Lua."
fi

TUNNEL_LOG="$(mktemp "${TMPDIR:-/tmp}/termai-cloudflared.XXXXXX")"
log "Iniciando túnel cloudflared para http://127.0.0.1:${TERMAI_GATEWAY_PORT}..."
cloudflared tunnel --no-autoupdate --url "http://127.0.0.1:${TERMAI_GATEWAY_PORT}" >"$TUNNEL_LOG" 2>&1 &
TUNNEL_PID=$!

PUBLIC_URL=""
for _ in $(seq 1 30); do
  if ! kill -0 "$TUNNEL_PID" 2>/dev/null; then
    warn "cloudflared encerrou inesperadamente."
    break
  fi
  PUBLIC_URL="$(grep -Eo 'https://[a-zA-Z0-9.-]+\.trycloudflare\.com' "$TUNNEL_LOG" | head -n 1 || true)"
  if [[ -n "$PUBLIC_URL" ]]; then
    break
  fi
  sleep 1
done

if [[ -n "$PUBLIC_URL" ]]; then
  log "============================================================"
  log "URL pública do túnel: $PUBLIC_URL"
  log "Aparelho alvo: $TERMAI_DEVICE_NAME"
  log "============================================================"
else
  warn "Não foi possível capturar a URL do túnel em 30s (túnel continua em execução)."
fi

log "Iniciando gateway TermAI em modo pareamento (Ctrl+C para encerrar tudo)..."
if command -v termai >/dev/null 2>&1; then
  termai gateway --pair --device "$TERMAI_DEVICE_NAME" &
  GATEWAY_PID=$!
elif [[ -f "$TERMAI_DIR/main.lua" ]] && command -v lua5.4 >/dev/null 2>&1; then
  (cd "$TERMAI_DIR" && lua5.4 main.lua gateway --pair --device "$TERMAI_DEVICE_NAME") &
  GATEWAY_PID=$!
elif [[ -f "$TERMAI_DIR/main.lua" ]] && command -v lua >/dev/null 2>&1; then
  (cd "$TERMAI_DIR" && lua main.lua gateway --pair --device "$TERMAI_DEVICE_NAME") &
  GATEWAY_PID=$!
else
  warn "Executável do TermAI não encontrado; mantendo apenas o túnel aberto."
  wait "$TUNNEL_PID"
  exit 0
fi

wait "$GATEWAY_PID"
