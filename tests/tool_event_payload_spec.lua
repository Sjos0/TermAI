package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path

local secret_mask = require("agent.runtime.secret_mask")
local tool_event = require("agent.runtime.tool_event_payload")
local events = require("agent.runtime.events")

local function assert_no_secret(text, secret, label)
  assert(not text:find(secret, 1, true), label .. " vazou segredo: " .. tostring(secret))
end

local function is_valid_utf8(s)
  local i, len = 1, #s
  while i <= len do
    local b = s:byte(i)
    local n
    if b < 0x80 then n = 1
    elseif b >= 0xC2 and b <= 0xDF then n = 2
    elseif b >= 0xE0 and b <= 0xEF then n = 3
    elseif b >= 0xF0 and b <= 0xF4 then n = 4
    else return false, i end
    if i + n - 1 > len then return false, i end
    for j = 1, n - 1 do
      local c = s:byte(i + j)
      if c < 0x80 or c > 0xBF then return false, i end
    end
    i = i + n
  end
  return true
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

-- 2. Corte UTF-8 seguro (500 bytes em detail e 2000 bytes em output) com acentos e emojis
local detail_utf8 = string.rep("a", 499) .. "é🚀fim"
local detail_cut = tool_event.summarize_args("exec", { command = detail_utf8 })
assert(detail_cut:find("[truncado]", 1, true), "detail truncado deve ter marcador")
assert(is_valid_utf8(detail_cut), "detail truncado não pode quebrar UTF-8")

local output_utf8 = string.rep("x", 1998) .. "🚀🔥ação"
local output_cut = tool_event.mask_and_truncate(output_utf8, 2000)
assert(output_cut:find("[truncado]", 1, true), "output truncado deve ter marcador")
assert(is_valid_utf8(output_cut), "output truncado não pode quebrar UTF-8")

-- 3. Mascaramento roda ANTES do corte (token cruzando a fronteira de 500 e 2000 bytes)
local cmd_cross = string.rep("a", 495) .. " ghp_PARTA" .. "PARTB12345"
local cmd_cross_res = tool_event.summarize_args("exec", { command = cmd_cross })
assert_no_secret(cmd_cross_res, "PARTA", "detail boundary leak")
assert_no_secret(cmd_cross_res, "PARTB12345", "detail boundary leak tail")
assert(cmd_cross_res:find("[truncado]", 1, true), "detail com token na fronteira deve truncar")

local out_cross = string.rep("b", 1994) .. " sk-BOUNDARY_TOP" .. "SECRET_TAIL"
local out_cross_res = tool_event.mask_and_truncate(out_cross, 2000)
assert_no_secret(out_cross_res, "BOUNDARY_TOP", "output boundary leak")
assert_no_secret(out_cross_res, "SECRET_TAIL", "output boundary leak tail")
assert(out_cross_res:find("[truncado]", 1, true), "output com token na fronteira deve truncar")

-- 4. Resumo de argumentos (exec, Read, Grep, Write, WebSearch)
assert(tool_event.summarize_args("exec", { command = "ls -la /tmp" }) == "ls -la /tmp")
assert(tool_event.summarize_args("Read", { path = "lib/a.lua", start_line = 10, end_line = 25 }) == "lib/a.lua:10-25")
assert(tool_event.summarize_args("Write", { path = "out.txt" }) == "out.txt")
assert(tool_event.summarize_args("Grep", { pattern = "foo", path = "src" }) == '"foo" in src')
assert(tool_event.summarize_args("web_search", { query = "lua 5.1" }) == "lua 5.1")

-- 5. Ponta a ponta: eventos ao vivo + histórico via app_facade para exec e Read sem duplicata
local live = {}
local sub_id = events.subscribe(function(ev)
  if ev.sessionId == "e2e-s1" then live[#live + 1] = ev end
end)
local ctx = { session_id = "e2e-s1", run_id = "run-1" }
local tc_exec = { id = "call_exec", name = "exec", args = { command = "echo oi && ls" } }
local tc_read = { id = "call_read", name = "Read", args = { path = "README.md" } }
tool_event.emit(ctx, "tool.completed", tc_exec, { status = "succeeded", success = true }, "[OK] oi")
tool_event.emit(ctx, "tool.completed", tc_read, { status = "succeeded", success = true }, "[OK] conteudo")
events.unsubscribe(sub_id)
assert(#live == 2, "não deve duplicar eventos ao vivo")
assert(live[1].payload.toolName == "exec" and live[1].payload.detail == "echo oi && ls")
assert(live[2].payload.toolName == "Read" and live[2].payload.detail == "README.md")

local fake_history = {
  { role = "user", content = "verifica aí", timestamp = "2026-12-23T10:00:00Z" },
  {
    role = "assistant", content = "", timestamp = "2026-12-23T10:00:01Z",
    tool_calls = {
      { id = "call_exec", ["function"] = { name = "exec", arguments = '{"command":"echo oi && ls"}' } },
      { id = "call_read", ["function"] = { name = "Read", arguments = '{"path":"README.md"}' } },
    },
  },
  { role = "tool", tool_call_id = "call_exec", content = "[OK] oi ghp_HISTOUT1", timestamp = "2026-12-23T10:00:02Z" },
  { role = "tool", tool_call_id = "call_read", content = "[OK] README ok", timestamp = "2026-12-23T10:00:03Z" },
}
package.loaded["session"] = { list = function() return {{ id = "e2e-s1", last_activity = "now" }} end }
package.loaded["session.store"] = { read_messages = function() return fake_history end }
package.loaded["models"] = { list_providers = function() return {} end, list = function() return {} end, get_active = function() return nil end }
package.loaded["agent.runtime.app_facade"] = nil
local facade = require("agent.runtime.app_facade")
local msgs = facade.messages("e2e-s1")
assert(#msgs == 4, "histórico não deve duplicar mensagens")
assert(msgs[3].tool == "exec" and msgs[3].detail == "echo oi && ls" and msgs[3].success == true)
assert_no_secret(msgs[3].output, "HISTOUT1", "history exec output")
assert(msgs[4].tool == "Read" and msgs[4].detail == "README.md" and msgs[4].success == true)


-- 3b. Teste estrito de ordem (mascarar ANTES de cortar):
-- A regex JSON exige a aspa final. Se cortar antes de mascarar, o valor de my_auth_token vaza.
local json_boundary = '{"my_auth_token":"' .. string.rep("Z", 495) .. 'END_SECRET"}'
local json_res = secret_mask.mask_and_truncate(json_boundary, 500, " … [truncado]")
assert_no_secret(json_res, "ZZZZZZZZZZ", "json secret boundary leak (cut ran before mask)")
assert_no_secret(json_res, "END_SECRET", "json secret tail leak")
assert(json_res:find("[REDACTED]", 1, true), "json secret deve ser mascarado como [REDACTED]")

print("tool_event_payload_spec: OK")
