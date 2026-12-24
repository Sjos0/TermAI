# Política Tailscale-First no Gateway (Refs Sjos0/TermAI-App#39)

Este documento descreve os novos módulos do gateway adicionados sem alterar o fluxo legado de `agent/gateway/pairing.lua`.

## Módulos
- `agent/gateway/tailscale_address.lua`: valida e normaliza endpoints `https://` MagicDNS (`*.ts.net`), IPv4 CGNAT Tailscale (`100.64.0.0/10`), IPv6 Tailscale (`fd7a:115c:a1e0::/48`) e loopback (`127.0.0.1`, `::1`, `localhost`).
- `agent/gateway/tailscale_policy.lua`: implementa autorização Tailscale-first sem código para tráfego vindo da tailnet autorizada, mantém o código apenas como fallback fora da tailnet e isola servidores, dispositivos e sessões por `tailnet_id`.
- `tests/gateway_tailscale_policy_spec.lua`: testes unitários independentes compatíveis com Lua 5.1 e 5.4.

## Premissas de segurança
1. **Rede privada como fator principal:** requisições de origem confiável (`100.64.0.0/10`, `fd7a:115c:a1e0::/48` ou loopback) e pertencentes a uma `tailnet_id` autorizada não exigem código de pareamento.
2. **Sem confiança irrestrita em rede pública:** origens fora da tailnet sem código válido de fallback são rejeitadas com `403 outside_tailnet`.
3. **HTTPS com validação estrita:** apenas esquema `https://` é aceito na normalização e no caminho principal; erros de certificado (`tls_verified == false`) retornam `495 tls_cert_invalid` e nunca são ignorados.
4. **Isolamento multiusuário por tailnet:** cada `tailnet_id` possui buckets isolados de servidores, dispositivos e sessões; leitura, criação de sessão e revogação entre tailnets são bloqueadas (`403 cross_tailnet`).
5. **Logs sem segredos:** use `safe_log_event(decision)` para registrar decisões sem códigos de pareamento, tokens ou senhas.

## Compatibilidade
O arquivo `agent/gateway/pairing.lua` permanece intacto para atender o fluxo de fallback quando o cliente estiver fora da tailnet.
