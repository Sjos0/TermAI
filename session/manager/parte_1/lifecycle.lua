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
    if not store.save_index(state._index) or not store.set_active(id) then return nil end
    store.write_header(id, generate.key())
    return id
  end

  function M.reset()
    if not store.delete_file(state._current) then return false end
    pcall(function() require("agent.runtime.activity_store").delete(state._current) end)
    local now = date_utils.now_iso()
    local updated, current = store.update_session(state._current, function(entry)
      entry.msg_count = 0
      entry.total_tokens = 0
      entry.compaction_count = 0
      entry.updated_at = now
      entry.last_activity = now
    end)
    if not updated then return false end
    local local_session = sess_ops.find_session(state._current)
    if local_session and current then
      for key, value in pairs(current) do local_session[key] = value end
    end
    store.write_header(state._current, generate.key())
    return true
  end

  function M.delete_current()
    if not store.delete_file(state._current) then
      return nil, "outra instância está usando o histórico; tente novamente depois"
    end
    local deleted_id = state._current
    pcall(function() require("agent.runtime.activity_store").delete(deleted_id) end)
    if not store.remove_session(deleted_id) then
      return nil, "não foi possível atualizar o índice após excluir a sessão"
    end
    local sessions = state._index.sessions
    for i, session in ipairs(sessions) do
      if session.id == deleted_id then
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
    if not store.save_index(state._index) or not store.set_active(next_session_id) then
      return nil, "não foi possível ativar a próxima sessão no índice"
    end
    store.write_header(next_session_id, generate.key())
    return next_session_id
  end
end
