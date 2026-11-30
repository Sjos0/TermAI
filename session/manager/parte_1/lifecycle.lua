-- lifecycle.lua — Operações públicas da sessão atual.
return function(M, N)
  local generate, store, state, date_utils, sess_ops =
    N.generate, N.store, N.state, N.date_utils, N.sess_ops

  function M.current()
    return state._current
  end

  function M.new()
    local id = sess_ops.create_session_entry()
    state._index.active, state._current = id, id
    store.save_index(state._index)
    store.write_header(id, generate.key())
    return id
  end

  function M.reset()
    if not store.delete_file(state._current) then return false end
    local current = sess_ops.find_session(state._current)
    if current then
      current.msg_count = 0
      current.total_tokens = 0
      current.compaction_count = 0
      current.updated_at = date_utils.now_iso()
      current.last_activity = date_utils.now_iso()
    end
    store.save_index(state._index)
    store.write_header(state._current, generate.key())
    return true
  end

  function M.delete_current()
    if not store.delete_file(state._current) then
      return nil, "outra instância está usando o histórico; tente novamente depois"
    end
    local sessions = state._index.sessions
    for i, session in ipairs(sessions) do
      if session.id == state._current then
        table.remove(sessions, i)
        break
      end
    end

    local next_session_id
    if #sessions > 0 then
      local sorted = {}
      for _, session in ipairs(sessions) do sorted[#sorted + 1] = session end
      table.sort(sorted, function(a, b)
        local ta = date_utils.parse_iso(a.last_activity or a.updated_at or "") or 0
        local tb = date_utils.parse_iso(b.last_activity or b.updated_at or "") or 0
        return ta > tb
      end)
      next_session_id = sorted[1].id
    else
      next_session_id = sess_ops.create_session_entry()
    end

    state._index.active, state._current = next_session_id, next_session_id
    store.save_index(state._index)
    store.write_header(next_session_id, generate.key())
    return next_session_id
  end
end
