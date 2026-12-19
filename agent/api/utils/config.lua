local M = {}

-- Resolve timeouts, retry policy and stream/buffer mode from the active config.
function M.get_req_cfg(ctx)
  local req = ctx.cfg and ctx.cfg.agents and ctx.cfg.agents.defaults
    and ctx.cfg.agents.defaults.request or {}
  local wait_timeout = req.wait_timeout or 0
  return {
    timeout = req.timeout or 180,
    idle_timeout = req.idle_timeout or 30,
    max_retries = req.max_retries or 10,
    mode = req.retry_mode or "exponential",
    static = req.retry_static or 5,
    rmax = req.retry_max or 30,
    wait_timeout = wait_timeout,
    request_mode = req.mode or ((wait_timeout > 0) and "buffer" or "stream"),
  }
end

return M
