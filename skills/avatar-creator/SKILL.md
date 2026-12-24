---
name: avatar-creator
description: Orienta o agente a criar ou atualizar o próprio avatar animado em SVG seguro (1:1) para o TermAI-App.
---
# Avatar do agente

Quando o usuário pedir para criar ou trocar o seu avatar:
1. Gere um **SVG quadrado** (`viewBox="0 0 256 256"`), leve (**até 200 KB**), com animação SMIL ou CSS simples.
2. **Não inclua** `<script>`, atributos `on*` (`onclick`, `onload`), `<foreignObject>`, `<iframe>`, `javascript:` ou links/fontes externas (`http://`, `https://`).
3. Salve o arquivo como `avatar.svg` no seu `workspace/` (ou envie via rota `PUT /agents/<id>/avatar`) e atualize `identity.json` com `"avatar": "avatar.svg"`.
4. Se o usuário preferir foto (`png`/`jpg`/`webp`, até 2 MB) ou vídeo curto em loop mudo (`mp4`/`webm`, até 5 MB / 10 s), ele pode enviar direto pelo app em Configurações → Agentes e identidade.
