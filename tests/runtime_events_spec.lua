package.path = "./?.lua;./?/init.lua;" .. package.path

local events = require("agent.runtime.events")
local hub = events.new({ generation = "runtime-spec", max_events = 16 })
local seen = {}
local listener = hub:subscribe(function(event)
  seen[#seen + 1] = event
end)

local first = hub:publish("run.started", "session-a", "run-a", { source = "test" })
assert(first.eventId == "runtime-spec:1", "event IDs must be ordered")
first.payload.source = "mutated"
assert(hub:since("runtime-spec:0")[1].payload.source == "test",
  "returned event payloads cannot mutate retained history")
assert(first.cursor == first.eventId, "cursor must identify the event")
assert(first.protocolVersion == 1, "event protocol version must be explicit")
assert(#seen == 1 and seen[1].type == "run.started", "subscribers receive events")

local replay = hub:since("runtime-spec:0")
assert(replay and #replay == 1 and replay[1].eventId == first.eventId, "cursor replay is exclusive")

local invalid, invalid_error = hub:since("not-a-cursor")
assert(invalid == nil and invalid_error == "invalid_cursor", "malformed cursors are rejected")

local foreign, foreign_error = hub:since("another-runtime:1")
assert(foreign == nil and foreign_error == "generation_mismatch", "foreign generations require a snapshot")

local future, future_error = hub:since("runtime-spec:99")
assert(future == nil and future_error == "cursor_ahead", "future cursors are rejected")

hub:unsubscribe(listener)
hub:publish("run.completed", "session-a", "run-a", {})
assert(#seen == 1, "unsubscribed listeners receive no further events")

for index = 1, 17 do
  hub:publish("test.event", "session-a", "run-a", { index = index })
end
local expired, expired_error = hub:since("runtime-spec:1")
assert(expired == nil and expired_error == "cursor_expired", "expired cursors require a snapshot")

print("runtime_events_spec: OK")
