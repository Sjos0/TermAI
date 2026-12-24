package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

local secret_mask = require("agent.runtime.secret_mask")
local tool_event = require("agent.runtime.tool_event_payload")

local function assert_no_secret(text, secret, label)
  assert(not text:find(secret, 1, true), label .. " vazou segredo: " .. tostring(secret))
end

-- 1. Mascaramento de segredos
local sample = table.concat({
  'curl -H "Authorization: Bearer super_secret_bearer_123"',
  '-H "x-api-key: xa_secret_456"',
  '-H "x-goog-api-key: xg_secret_789"',
  'ghp_GHSECRET000111 github_pat_PATSECRET222 sk-proj-SKSECRET333 AIzaGOOGLEKEY444',
  'https://example.com/api?key=QUERYKEY555&token=QTOKEN666',
  'TOKEN="ENVTOKEN777" PASSWORD=PASS888 api_key=MYAPIKEY999',
  '{"api_key":"JSONKEY000","token":"JSONTOK111","password":"JSONPASS222"}',
}, " ")
local masked = secret_mask.mask(sample)
for _, s in ipairs({
  "super_secret_bearer_123", "xa_secret_456", "xg_secret_789",
  "GHSECRET000111", "PATSECRET222", "SKSECRET333", "GOOGLEKEY444",
  "QUERYKEY555", "QTOKEN666", "ENVTOKEN777", "PASS888", "MYAPIKEY999",
  "JSONKEY000", "JSONTOK111", "JSONPASS222",
}) do
  assert_no_secret(masked, s, "secret_mask")
end

-- 2. Resumo de argumentos (exec, Read, Grep, Write, WebSearch)
assert(tool_event.summarize_args("exec", { command = "ls -la /tmp" }) == "ls -la /tmp")
assert(tool_event.summarize_args("Read", { path = "lib/a.lua", start_line = 10, end_line = 25 }) == "lib/a.lua:10-25")
assert(tool_event.summarize_args("Write", { path = "out.txt" }) == "out.txt")
assert(tool_event.summarize_args("Grep", { pattern = "foo", path = "src" }) == '"foo" in src')
assert(tool_event.summarize_args("web_search", { query = "lua 5.1" }) == "lua 5.1")
local cmd_masked = tool_event.summarize_args("exec", { command = "curl -H 'Authorization: Bearer SECRET_CMD_1' https://x" })
assert(cmd_masked:find("curl", 1, true), "comando exec preservado")
assert_no_secret(cmd_masked, "SECRET_CMD_1", "summarize_args")

-- 3. Truncamento
local long_out = string.rep("A", 2500) .. " ghp_TAILSECRET999"
local trunc = tool_event.mask_and_truncate(long_out, 100)
assert(#trunc < 140 and trunc:find("[truncado]", 1, true), "truncamento aplicado")
assert_no_secret(trunc, "TAILSECRET999", "truncate")

-- 4. build_payload inclui detail + output mascarado
local p = tool_event.build_payload(
  { id = "tc_1", name = "exec", args = { command = "echo ghp_ABC123" } },
  { status = "succeeded", success = true },
  "ok Bearer OUTSECRET456"
)
assert(p.toolCallId == "tc_1" and p.toolName == "exec")
assert(p.detail and p.detail:find("echo", 1, true), "detail presente no payload")
assert_no_secret(p.detail, "ABC123", "payload.detail")
assert(p.output and p.output:find("ok", 1, true), "output presente no payload")
assert_no_secret(p.output, "OUTSECRET456", "payload.output")

-- 5. app_facade.messages reconstrói nome real da tool, detail mascarado e output truncado
local fake_history = {
  { role = "user", content = "verifica aí", timestamp = "2026-12-23T10:00:00Z" },
  {
    role = "assistant", content = "", timestamp = "2026-12-23T10:00:01Z",
    tool_calls = {{ id = "call_42", ["function"] = { name = "exec", arguments = '{"command":"curl -H \\"Authorization: Bearer HISTSECRET1\\" https://ok"}' } }},
  },
  { role = "tool", tool_call_id = "call_42", content = "[OK] resposta com sk-HISTOUT2 " .. string.rep("x", 2200), timestamp = "2026-12-23T10:00:02Z" },
}
package.loaded["session"] = { list = function() return {{ id = "s1", last_activity = "now" }} end }
package.loaded["session.store"] = { read_messages = function() return fake_history end }
package.loaded["models"] = { list_providers = function() return {} end, list = function() return {} end, get_active = function() return nil end }
package.loaded["agent.runtime.app_facade"] = nil
local facade = require("agent.runtime.app_facade")
local msgs = facade.messages("s1")
assert(msgs[3].tool == "exec", "histórico deve expor nome real da tool em vez do id")
assert(msgs[3].detail and msgs[3].detail:find("curl", 1, true), "histórico deve expor detail")
assert_no_secret(msgs[3].detail, "HISTSECRET1", "history.detail")
assert(msgs[3].output and msgs[3].output:find("[truncado]", 1, true), "histórico deve truncar output")
assert_no_secret(msgs[3].output, "HISTOUT2", "history.output")
assert(msgs[3].success == true, "histórico deve marcar success")

print("tool_event_payload_spec: OK")
