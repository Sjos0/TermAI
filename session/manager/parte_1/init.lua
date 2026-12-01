-- init.lua — Inicialização e recuperação da sessão ativa.
return function(M, N)
  local generate, store, state, date_utils, reset_pol, sess_ops, orphan =
    N.generate, N.store, N.state, N.date_utils, N.reset_pol, N.sess_ops, N.orphan

  function M.init(session_config)
    state._config = session_config or {}
    local directory_ready, directory_error = store.ensure_dir()
    if not directory_ready then
      return nil, directory_error or "não foi possível criar ou proteger o diretório de sessões"
    end
    local loaded_index, index_error = store.load_index()
    if not loaded_index then
      return nil, index_error or "não foi possível carregar o índice de sessões"
    end
    state._index = loaded_index
    local recovered, orphan_error = orphan.scan()
    if recovered == nil then
      return nil, orphan_error or "não foi possível verificar sessões órfãs"
    end

    if not state._index.active or not sess_ops.find_session(state._index.active) then
      local id = sess_ops.create_session_entry()
      state._index.active = id
      if not store.save_index(state._index) or not store.set_active(id) then
        return nil, "não foi possível persistir a nova sessão no índice"
      end
    end
    state._current = state._index.active
    store.write_header(state._current, generate.key())

    local maintenance = state._config.maintenance or {}
    if maintenance.auto_cleanup then M.cleanup(false) end

    local current = sess_ops.find_session(state._current)
    if current then
      local reason
      if reset_pol.needs_daily_reset(current) then
        reason = "daily"
      elseif reset_pol.needs_idle_reset(current) then
        reason = "idle"
      end
      if reason then
        local old = state._current
        local new_id = sess_ops.create_session_entry()
        local next_session = sess_ops.find_session(new_id)
        if next_session then
          next_session.last_reset = reason .. ":" .. date_utils.now_iso()
        end
        state._index.active, state._current = new_id, new_id
        if not store.save_index(state._index) or not store.set_active(new_id) then
          return nil, "não foi possível persistir a troca de sessão no índice"
        end
        store.write_header(state._current, generate.key())
        return {reason = reason, from = old, to = new_id}
      end
    end
    return nil
  end
end
