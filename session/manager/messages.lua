-- messages.lua — Fachada das operações de persistência de mensagens.
return {
  save_message = require("session.manager.messages.save_message"),
  save_compaction = require("session.manager.messages.save_compaction"),
  get_last_compaction = require("session.manager.messages.get_last_compaction"),
}
