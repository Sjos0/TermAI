-- tests/agent_avatar_spec.lua — Testes de avatar, sanitização de SVG e limites de tamanho.
package.path = "./?.lua;./?/init.lua;./lib/?.lua;" .. package.path
local portable_tmp = require("tests.helpers.tmp")
local paths = require("tools.agents.paths")
local avatar = require("agent.runtime.agent_avatar")

local tmp = portable_tmp.name("termai_avatar_test")
os.execute("mkdir -p '" .. tmp .. "/workspace'")
paths.base_override = tmp

local cfg = { agents = { list = {} } }

-- 1. Estado padrão sem avatar
local d = avatar.read_avatar("main", cfg, false)
assert(d and d.is_default == true, "expected default avatar")

-- 2. SVG válido com animação SMIL
local good_svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><circle cx="32" cy="32" r="20"><animate attributeName="r" values="18;22;18" dur="2s" repeatCount="indefinite"/></circle></svg>'
local saved, err = avatar.write_avatar("main", "svg", avatar.b64_encode(good_svg), cfg)
assert(saved and not err and saved.hash and #saved.hash == 16, "valid svg save failed")

local loaded = avatar.read_avatar("main", cfg, false)
assert(loaded and loaded.is_default == false and loaded.mime == "image/svg+xml", "read svg failed")
assert(loaded.data_base64 and avatar.b64_decode(loaded.data_base64) == good_svg, "svg roundtrip mismatch")

local meta_only = avatar.read_avatar("main", cfg, true)
assert(meta_only and meta_only.hash == saved.hash and meta_only.data_base64 == nil, "meta_only should omit data")

-- 3. Sanitização rejeita SVGs perigosos
local bad_svgs = {
  '<svg><script>alert(1)</script></svg>',
  '<svg onload="alert(1)"></svg>',
  '<svg><foreignObject><div>x</div></foreignObject></svg>',
  '<svg><image href="https://evil.example/x.png"/></svg>',
  '<svg><style>@import "https://evil.example/a.css";</style></svg>',
}
for _, b in ipairs(bad_svgs) do
  local _, berr = avatar.write_avatar("main", "svg", avatar.b64_encode(b), cfg)
  assert(berr and berr.code == "unsafe_svg", "expected unsafe_svg for: " .. b)
end

-- 4. Limite SVG (> 200 KB)
local huge_svg = '<svg>' .. string.rep("a", 200 * 1024 + 10) .. '</svg>'
local _, herr = avatar.write_avatar("main", "svg", avatar.b64_encode(huge_svg), cfg)
assert(herr and herr.code == "avatar_too_large", "expected avatar_too_large for huge svg")

-- 5. Resetar para padrão
local del = avatar.delete_avatar("main", cfg)
assert(del and del.is_default == true, "delete should reset to default")
local after = avatar.read_avatar("main", cfg, false)
assert(after and after.is_default == true, "after delete should be default")

print("agent_avatar_spec: OK")
