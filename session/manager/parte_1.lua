-- parte_1.lua — Fachada de inicialização e ciclo de vida da sessão.
return function(M, N)
  require("session.manager.parte_1.init")(M, N)
  require("session.manager.parte_1.lifecycle")(M, N)
end
