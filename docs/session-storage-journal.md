# Session storage: append-only journal

## Goals

The session store must coordinate multiple TermAI processes without relying on an
OS-specific locking executable. The application runtime therefore does not require
flock or the util-linux package. No third-party dependency was added.

The journal format is intended to work on Termux/Linux, macOS and Windows using
the standard Lua runtime and platform filesystem commands already provided by
the operating system.

## On-disk layout

- Existing <session>.jsonl files remain a readable legacy base.
- .journal/session-<hex-session-id>/writer-<writer-id>.jsonl contains immutable
  per-process event shards for that session.
- .snapshots/session-<hex-session-id>/snapshot-v1-*.json contains versioned
  materialized session projections.
- .index-journal/writer-<writer-id>.jsonl contains index events.
- .index-snapshots/snapshot-v1-*.json contains versioned index projections.

Session IDs are hex-encoded for journal directory names so separators and
hyphens round-trip without collisions. Legacy JSONL filenames retain their
historical naming convention.

## Journal events

Each event includes a writer ID, per-writer sequence, event ID, Lamport clock
and timestamp. Each process writes only to its own shard; no two processes
append to the same file. A partial final line after a crash is ignored during
replay, while complete earlier lines remain available.

Readers merge shards deterministically. A read observes the highest Lamport
clock; the next append advances it. This preserves causal order when one
process reads another process's event before appending a response. Concurrent
events with no observed dependency are ordered deterministically by timestamp,
writer ID and sequence.

## Snapshots and replay

Snapshots are immutable, schema-versioned checkpoints. They include the
materialized entries/index and a vector frontier mapping each writer ID to the
highest sequence included. A snapshot is used only if it is valid and its
frontier dominates all other available snapshots. If snapshots are concurrent
or incomparable, the reader safely replays from the legacy base and all
journal events.

Snapshots are written to a unique temporary file and published with a same-
directory rename. The legacy base file's signature is stored in the snapshot.
If an older TermAI version changes the legacy JSONL/index file, the signature
changes and the snapshot is ignored; the reader replays the current legacy
base plus the journal.

Session snapshots are produced after compaction/reset and periodically after
journal appends. Index snapshots are produced periodically after index events.
Journal shards are not deleted or truncated by snapshot creation.

## Compaction and reset

Compaction is represented by an event, not an in-place transcript rewrite. It
contains the expected previous compaction ID, the IDs of messages covered by
the summary, and the retained recent messages. Replay accepts the event only
when the expected base version still matches and all covered IDs are present.
Messages written concurrently but absent from the compaction snapshot remain
in the materialized transcript.

Reset is also an append-only event scoped to the message IDs observed by the
resetting process. It removes those messages and the prior header/compaction
state, but does not discard concurrent messages outside that observed set.
Both operations publish a new versioned snapshot after successful validation.

## Index consistency

Index changes are events:
- session_created adds a session once.
- session_patch stores absolute field patches and commutative increments for
  counters such as message and compaction counts.
- session_deleted is a tombstone; stale snapshots cannot resurrect a deleted
  session.
- active_changed updates the active session unless it has been tombstoned.

A stale in-memory index is never written back over the current projection.
Counter increments are replayed rather than calculated from a stale snapshot.

## Flush cursor

The flush cursor is persisted by the ID of the last flushed message, not only
by its numeric array position. If a concurrent compaction reloads the history,
the cursor is rebased by that ID. If the anchor no longer exists, processing
restarts from the first non-system message; reprocessing is safer than skipping
messages.

## Security and portability

All session IDs are validated. Storage, journal, shard and snapshot paths reject
symlink/reparse-point components. Storage directories are private (POSIX mode
0700; Windows ACL restricted to the current user). Directory enumeration and
path resolution use platform-specific standard commands; no external lock
program is required.

## Operational trade-offs

Append-only shards preserve concurrent writes and avoid lock contention, but
they grow over time. Snapshots accelerate replay; they do not currently prune
historical shards. A future retention/compaction policy must be designed
separately and must preserve recovery guarantees before deleting old events.

Older TermAI versions can still supply the legacy base to this version, but
they do not read new journal events. Running an older writer concurrently with
a journal-aware version is therefore not a supported mixed-version workflow.
