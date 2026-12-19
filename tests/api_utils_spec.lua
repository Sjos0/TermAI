package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local utils = require("agent.api.utils")
local cfg = utils.get_req_cfg({ cfg = { agents = { defaults = { request = {
  timeout = 12, idle_timeout = 4, max_retries = 3, retry_mode = "static",
  retry_static = 2, retry_max = 8, wait_timeout = 0,
}}}}})
assert(cfg.timeout == 12 and cfg.max_retries == 3 and cfg.request_mode == "stream")
assert(utils.wait_time(3, cfg) == 2, "static retry delay is preserved")
assert(utils.wait_time(4, { mode = "exponential", rmax = 8 }) == 8)
assert(utils.is_overflow_error("maximum context length exceeded"))
assert(not utils.is_overflow_error("temporary network error"))
assert(utils.strip_thinking_tags("a<think>private</think>b") == "ab")
assert(utils.estimate_tokens({ { content = "1234567" } }) == 6)
local ctx = { msgs = { { content = string.rep("x", 35) } }, tokens = 1 }
utils.ensure_tokens(ctx)
assert(ctx.tokens >= utils.estimate_tokens(ctx.msgs))
local bearer = assert(utils.build_headers({ api_key = "abc", auth_style = "bearer" }))
assert(bearer.Authorization == "Bearer abc")
local google = assert(utils.build_headers({ api_key = "xyz", auth_style = "x-goog-api-key" }))
assert(google["x-goog-api-key"] == "xyz")
assert(utils.build_headers({ api_key = "bad\nInjected: x", auth_style = "bearer" }) == nil)
assert(utils.build_auth({ api_key = "abc", auth_style = "bearer" }):find("Bearer abc", 1, true))
assert(utils.redact_endpoint("https://host/?key=secret&x=1"):find("[REDACTED]", 1, true))
assert(utils.redact_secret("token=abc", "abc") == "token=[REDACTED]")
assert(utils.make_tmp_path() ~= utils.make_tmp_path())
assert(type(utils.BASE) == "string")
print("api_utils_spec: OK")
