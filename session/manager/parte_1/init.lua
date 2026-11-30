-- init.lua — Inicialização e recuperação da sessão ativa.
return function(M, N)
  local file_lock = require("session.store.file_lock")
  local generate, store, state, date_utils, reset_pol, sess_ops, orphan =
    N.generate, N.store, N.state, N.date_utils, N.reset_pol, N.sess_ops, N.orphan

  function M.init(session_config)
    if not file_lock.available() then
      return nil, "flock ausente; instale o pacote util-linux com: pkg install util-linux"
    end
    state._config = session_config or {}
    store.ensure_dir()
    state._index = store.load_index()
    orphan.scan()

    if not state._index.active or not sess_ops.find_session(state._index.active) then
      local id = sess_ops.create_session_entry()
      state._index.active = id
      store.save_index(state._index)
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
        store.save_index(state._index)
        store.write_header(state._current, generate.key())
        return {reason = reason, from = old, to = new_id}
      end
    end
    return nil
  end
end
