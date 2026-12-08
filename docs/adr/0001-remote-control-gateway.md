# ADR-0001: Remote Control Gateway — runtime boundary and operating model

- **Status:** Accepted — maintainer approval explicitly confirmed by the repository owner on 2026-12-08. The P0 direction is approved; implementation gates below remain required before the Gateway is considered complete.
- **Date:** 2026-12-07
- **Issue:** [#386 — Remote Control Gateway](https://github.com/Sjos0/TermAI/issues/386)
- **Decision owners:** TermAI maintainers
- **Scope:** runtime ownership, lifecycle, transport, event recovery, concurrency and trust boundary. This ADR does not freeze the complete HTTP schema or event payloads.

## Context and repository evidence

The current repository is a demand-driven CLI/TUI, not a resident server:

- `main.lua` dispatches CLI commands; `agente.lua` builds one context, runs startup and enters `agent.main_loop.run(ctx)`.
- `agent.main_loop` owns the interactive input loop and invokes `agent.loop.rodar(ctx, ...)` for a turn. `agent.loop` is the reusable ReAct engine, but its context and surrounding UI/hooks are not yet a transport-neutral runtime service.
- `commands/run.lua` is a one-shot headless runner. It creates a new session for that invocation and exits; it is not a long-lived host.
- `agente_telegram.lua` and `channels/telegram.lua` demonstrate an alternate entry point. The Telegram bridge calls the same agent loop and persistence helpers, but it duplicates part of the main-loop orchestration and runs its own long-poll loop. It is a precedent, not a complete channel abstraction.
- `agent/hooks/approval_backend.lua` and `ui.set_sink` are process-global mutable backend/sink registrations. They are not, by themselves, safe per-device or per-session routing primitives.
- `session/manager/state.lua` holds process-local singleton state (`_current`, `_index`, `_config`). Session operations implicitly use the current session.
- `docs/session-storage-journal.md` documents append-only per-writer shards, immutable snapshots and deterministic replay for concurrent process writes. This protects storage writes; it does **not** provide a runtime turn scheduler, per-session context isolation, or event fan-out.
- The initial Lua 5.4 environment did not include Copas. LuaSocket and LuaSec are available as optional dependencies, but a cooperative server dispatcher must be declared and installed explicitly for Gateway mode.
- Telegram's `allowed_chat_ids` is a channel-specific allowlist. It is not a reusable device identity, pairing, token lifecycle or session-scoped authorization system.

These observations were taken from the checked-out `main` at `50f4680` (v1.42.3), then verified against the source files named above. They are not claims that every deployment has identical optional packages installed.

## Decision

### 1. Runtime ownership and lifecycle

The Gateway is an **optional host mode of TermAI**, implemented as Lua 5.4 modules in the same process as the TermAI runtime. It is not a sidecar with a second engine and not an always-on requirement.

- The Gateway transport is a replaceable Lua adapter over the existing runtime; it must not proxy to a second TermAI process or recreate the agent loop in another language.
- One TermAI runtime process owns its contexts, active turns, permissions and event dispatch. HTTP/SSE handlers are adapters over that runtime; they must not independently rebuild a second engine or manipulate session files.
- The existing `TermAI tui` and `TermAI run` behavior remains available and unchanged when Gateway mode is not requested.
- A future explicit `TermAI gateway start` mode owns the runtime in the foreground. It may run headless; a combined local-TUI adapter may be enabled without starting another runtime process.
- Do not start a separate Gateway process alongside an independently running TUI and let both mutate the same active runtime/session. Until a supported local IPC/attach contract exists, those are separate runtime owners and cannot promise live shared context.
- `TermAI run` remains a finite, isolated execution and must not open a listener implicitly.
- No automatic daemon, boot service, public bind or backgrounding is introduced by installation or ordinary TUI startup.

| Environment | Startup and supervision | Shutdown and recovery |
|---|---|---|
| Android / Termux | Explicit foreground command; user keeps the process alive. No promise of continuous background execution or Android autostart. | Ctrl-C/normal exit performs graceful shutdown. Android may kill the process; clients reconnect and recover from the Gateway snapshot/event cursor when the host is available again. |
| Linux / VPS, interactive | Explicit foreground Gateway command; optional local TUI adapter shares the same process/runtime. | Graceful signal handling; active run state is reported, not silently replayed as a new run. |
| Linux / VPS, headless | Same Gateway runtime in foreground, optionally supervised by systemd configured by the operator. systemd is a deployment wrapper, not a TermAI runtime dependency. | Stop/restart is explicit and observable. A restart creates a new process/runtime generation; clients must refresh capabilities and snapshots. |
| One-shot / cron | Existing `TermAI run` path, no Gateway listener. | Process exits after its task and optional subagent wait. |

### 2. Domain boundary

Create a transport-neutral **Remote Runtime Facade** between the Gateway transport and TermAI domain modules.

- The facade owns semantic operations for capability discovery, session operations, starting/cancelling turns, event subscription/snapshot, approval decisions, and sanitized run receipts.
- It delegates to the existing session manager/store, agent loop/streaming, tools, permissions and subagent APIs. It is the only layer allowed to coordinate those modules for remote requests.
- HTTP/SSE handlers validate protocol input, authenticate/authorize, map DTOs and call the facade. They do not import TUI renderers/input, call session store internals directly, read/write session JSONL, or edit TermAI configuration files.
- The TUI and future remote channel should call the same runtime turn/scheduling boundary. Telegram should be migrated to that boundary when its behavior is covered by contract tests; do not copy its bridge orchestration into the Gateway.
- Runtime facade APIs take explicit session/run identifiers. They must not rely on changing a process-global `session.current()` to service a remote request.

### 3. Transport and protocol

Use **HTTPS/JSON for commands and queries, plus Server-Sent Events (SSE) for server-to-client event delivery** in protocol v1.

- Commands, session CRUD, pairing, approval decisions, cancellation requests, capabilities and snapshots use versioned HTTP/JSON resources under `/api/v1`.
- SSE carries ordered run/session events. Client-to-server decisions remain ordinary authenticated HTTP requests; a bidirectional WebSocket is not needed for this first protocol.
- Do not expose raw provider streaming chunks as the public contract. Normalize them into typed, correlated events at the runtime facade.
- HTTP and SSE share the same authentication, authorization, rate limits and protocol version.
- WebSocket is deferred unless measured requirements demonstrate a need that SSE + HTTP cannot meet.

This is a protocol decision, **not** approval to add an arbitrary networking package. The selected implementation is Copas 4.12.0 as the cooperative dispatcher, using LuaSocket for TCP and LuaSec for TLS; luaossl supplies secure random bytes and SHA-256. The listener runs in the selected Lua 5.4 process and shares the runtime facade and scheduler. The live TCP integration contract is exercised by `tests/copas_gateway_http_spec.lua`. Copas/LuaSocket/LuaSec/luaossl are optional dependencies required only for explicit Gateway mode; fail closed if any required module or listener cannot be created. Do not shell out to an untracked service.

### 4. Event identity, ordering and recovery

- Every accepted turn receives a stable opaque `runId`; every event includes `protocolVersion`, `eventId`, `sessionId`, `runId` (when run-scoped), type, timestamp and a typed payload.
- Events for one run have a strictly increasing sequence/cursor assigned by the host. A client may observe duplicate delivery after reconnect; it must be able to deduplicate by `eventId`.
- The Gateway exposes a snapshot containing runtime generation, session state, active run state, pending approval state and the last event cursor known to the host.
- Reconnect resumes after a cursor while it remains retained. If the cursor is unknown, expired or belongs to another run/session, return a typed cursor error and require a fresh snapshot before streaming; never silently restart the turn.
- A client disconnect does not cancel a run. Gateway shutdown is a separate host lifecycle event and must produce an explicit interrupted/unknown run outcome if the final outcome cannot be confirmed.
- Persist Gateway event records separately from the canonical session transcript. Session JSONL/journal remains owned by `session/`; event records are transport recovery data, not a second conversation history.

### 5. Concurrency and session consistency

- The target policy is **at most one active turn per session**, shared by TUI and every remote device. A conflicting send receives a typed `409 session_busy` response identifying the active run; it is not silently merged with or appended to that run.
- The scheduler and runtime facade, not the HTTP handler or storage journal, enforce this invariant. Every event is correlated to exactly one run.
- Before enabling more than one active session in a runtime process, refactor session/context state so each context has an explicit session identity. The current process-global `session.manager.state` is insufficient for concurrent independent contexts.
- The append-only storage journal remains useful for cross-process persistence safety, but does not replace runtime serialization. Do not claim multi-run safety from the journal alone.
- TUI and remote sends use the same scheduler. Until that integration exists, Gateway P0 must not advertise concurrent TUI/remote turns as supported.

### 6. Trust, pairing and authorization

- Default listener bind is loopback only. Any non-loopback bind requires explicit operator configuration and TLS. A VPN/private network is the preferred first deployment path, but is not an authentication mechanism.
- Pairing uses a short-lived, single-use code created by an already-authorized local operator. Pairing codes are rate-limited and invalidated after use/expiry.
- Each paired device receives its own high-entropy credential. Store only a verifier/hash on the host; support individual expiry, rotation and immediate revocation. Credential generation must use a cryptographically secure RNG and fail closed if unavailable.
- Device identity is not blanket permission. Every operation checks device scope and the requested session/run relationship. Initial scopes are read sessions/events, send/cancel runs, and decide approvals; grant only what the pairing flow explicitly selected.
- Approval decisions are explicit, authenticated, scoped to the pending approval/session/run and applied at most once through the existing runtime permission mechanism. The Gateway must never turn a pending approval into an automatic allow.
- Provider API keys, environment secrets, arbitrary shell, arbitrary filesystem access and raw config mutation are never part of the remote API. Logs and DTOs redact credentials and sensitive provider metadata.
- Apply rate limits and payload limits to pairing, authentication, commands, SSE connections and reconnection. Authentication/authorization failures are explicit and auditable without logging tokens or full prompts by default.

## Consequences

**Benefits:** one engine remains authoritative; ordinary TUI/one-shot usage stays optional and independent; transport is replaceable; event replay and concurrency have testable invariants; device identity is separated from resource authorization.

**Costs:** a runtime facade and scheduler must be extracted before the transport can be considered complete; current process-global session/context state needs redesign for multi-session concurrency; an HTTP/SSE server implementation must be selected and validated across environments; Gateway event retention and credential storage add operational responsibilities.

**Compatibility:** protocol v1 is additive. No existing command, TUI path, session format or provider configuration is changed by this ADR. The Gateway remains opt-in and must fail without affecting ordinary TermAI startup.

## Implementation gates and acceptance invariants

1. Audit and contract-test the runtime facade against the existing TUI and Telegram paths before publishing endpoint schemas.
2. Prove the runtime owner/lifecycle matrix on Termux and Linux; prove the TUI can coexist only when attached to the same runtime process.
3. Prove one active run per session, typed conflict behavior, and no cross-run event mixing.
4. Prove SSE cursor resume, duplicate suppression, snapshot fallback and client-disconnect independence.
5. Prove pairing expiry/use-once, per-device revocation, scope checks, IDOR denial and approval single-application.
6. Publish OpenAPI and event schemas only from implemented DTOs and observed runtime events; do not freeze the Issue's suggested endpoints or event names before these gates.
7. Keep P1/P2 capabilities hidden unless the runtime facade advertises them as available.

## Explicitly deferred

- An alternate transport/server implementation; Copas is the selected P0 dispatcher.
- Exact CLI flags, configuration keys, storage schema and endpoint field names.
- Multiple simultaneously active sessions/runs before explicit context isolation is implemented.
- WebSocket, public internet exposure, automatic daemon installation and remote arbitrary configuration.
- Full P1/P2 models, tools, subagents, automations and administrative surfaces.


## Maintainer acceptance and implementation record

The repository owner explicitly accepted this ADR in the implementation conversation on
2026-12-08. The first transport slice now lives in `agent/gateway/http_server.lua` and
uses Copas 4.12.0. It includes bounded HTTP/1.1 parsing, bearer-token scopes, pairing
exchange, HTTP/JSON runtime routes and SSE replay/snapshot delivery. The initial live TCP
integration tests pass with Copas 4.12.0 on Lua 5.4.

This does not close all implementation gates. Cursor-expiry/replay edge cases, duplicate
suppression, client-disconnect independence, TUI/runtime ownership, approval single-use,
Termux validation and deployment lifecycle still require dedicated contract coverage.
