# Performance and resource use — deep audit, 2026-12-19

## What I measured and how

This report is about speed, disk use and memory. Every number below came from a command I ran tonight.

- **Machine caveat (said once).** All numbers are from this Mac. Other audit agents were running at the same
  time. Treat absolute times as rough. Trust the ratios and the counts (files loaded, statements run, bytes written).
- **Start-up.** I ran `bundle exec ruby -I gems/*/lib -e 'require "..."'` and counted the new entries in
  `$LOADED_FEATURES`. I timed the command line with `time ... gems/tamoz-agent-cli/exe/tamoz --version`.
- **Database.** There is one schema file, `gems/tamoz-sqlite/migrations/0028.sql`. I built a scratch database from it.
  A script then pulled every SQL statement out of `gems/*/lib` (280 found, 267 could be planned, 13 could not because
  of Ruby interpolation) and ran `EXPLAIN QUERY PLAN` on each. I timed five of the scanning queries on synthetic rows.
- **Per-step cost.** I ran a real compiled graph (one seed node, then five small nodes) on the real SQLite adapter,
  with a state of 0, 200 and 1,000 messages of 2 KB each. I wrapped `JSON.generate`, `JSON.parse`, the canonical
  JSON function and the SQLite driver to count calls and bytes.
- **Tests.** I timed two test files, one at a time.
- I changed no file in the repository except this report. Scratch files were deleted. No process was left running.

Not everything in the brief was reached in the time box. See "Not checked" at the end.

## Summary table

| # | Title | Severity | Confidence | Effort |
|---|---|---|---|---|
| 1 | Every graph step writes the whole state to disk again; cost per step grows with the size of the conversation | High | Measured (graph and SQLite); suspected (size of the real agent's state) | S to stop the disk growth, M to stop the rewrite |
| 2 | The channel tables have no index except their primary key; about 30 queries scan the whole table | Medium | Measured | S |
| 3 | One session object per sub-agent task is cached for the life of the worker | Medium | Confirmed by reading | S |
| 4 | A step runs about 37 SQL statements in about 5 transactions; 38% are three repeated guard reads | Low | Measured | M (leave it for now) |
| 5 | The whole state is turned into JSON about 6 times per step and parsed about twice | Low | Measured | S to M |
| 6 | The cheapest command (`--version`) takes 0.66 s and loads 822 files, including a JSON-schema library it does not need | Low | Measured | S |
| 7 | Opening the database gem loads the gRPC and protobuf libraries | Low | Measured | S |
| 8 | Memory full-text rows are found by a full scan of the search table on every memory purge and count | Low | Confirmed by query plan, not timed | S |
| 9 | About one second of every single-file test run is start-up; the gate itself already shares the start-up | Fine | Measured (2 files); gate confirmed by reading | none |
| 10 | The work-claim list query | Fine | Measured | none |
| 11 | Database connection settings | Fine | Confirmed by reading | none |
| 12 | Canonical JSON and hashing speed | Fine | Measured | none |
| 13 | Every idle pass lists only the first 50 sub-agent task records by key, finished ones included, and those records are never deleted | Medium | Confirmed by reading (the window); suspected (the effect) | S |

## Findings

### 1. Every graph step writes the whole state to disk again (High)

**What is wrong.** Each step stores a new checkpoint row that holds the complete state, not the change. A node that
only adds 1 to a counter still rewrites every message. So the bytes written per step equal the size of the state,
and a conversation that grows by one message per step writes a total that grows with the square of its length.

**Evidence.** Graph of 6 nodes on the real adapter. Only the first node touches the messages. Three runs each.
The insert is at `gems/tamoz-sqlite/lib/tamoz/sqlite/checkpoint_committer.rb:93`.

| Messages in state | Size of one checkpoint | Checkpoint bytes written per run (7 rows) | Time per run |
|---|---|---|---|
| 0 | 0.7 KB | 4 KB | 8 ms |
| 200 (0.41 MB) | 0.42 MB | 2.52 MB | 74 to 86 ms |
| 1,000 (2.0 MB) | 2.11 MB | 12.65 MB | 359 to 476 ms |

The same six steps cost 10 times more at 200 messages and about 50 times more at 1,000. Query used:
`SELECT count(*), sum(length(payload)), max(length(payload)) FROM tamoz_checkpoints`.

**Why it matters.** At 200 messages each step costs about 12 ms and 0.42 MB of disk. At 1,000 messages it is about
70 ms and 2.1 MB per step. A thread of 1,000 steps at that size would write about 2 GB. The first wave already found
that nothing calls the checkpoint pruner, so these rows are never removed. The two problems multiply.

**Deep dive.** The time does not go to Ruby. In the 200-message run, JSON writing took 3.3 ms, JSON reading 2.4 ms and
canonical JSON 1.6 ms, out of 79 ms. The rest is SQLite writing megabytes with a disk sync on every commit.
What I did not verify: how big the real agent's graph state gets. Two facts point each way.
The agent's episode graph declares two lists that only grow, `model_receipts` and `tool_results`, both with
`reduce: :append` (`gems/tamoz-agent/lib/tamoz/agent/episode_graph.rb:47-48`), and it keeps the whole `episode`,
`snapshot` and `document` in state (lines 41-53). So each tool result is rewritten on every later step of the
episode. Against that, I could not measure a real size: the one local runtime database I found
(`.runtime-telegram/runtime.sqlite3`, read from a scratch copy, sizes only) has zero checkpoint rows.
One query on a used runtime database answers it (see "How to prove").

**Recommended fix (simplest first).**
1. Measure a real runtime database first. Do not build anything before that number exists.
2. Call the existing pruner after a request completes, keeping the last few checkpoints of a thread. This is the
   first wave's finding; it removes the disk growth with no new machinery. The retention number is an owner decision.
3. Only if step time is still a problem: keep large, append-only lists out of graph state. Write that as a future
   plan, not code, per the owner rule on deferring complexity.

**How to prove the fix.** Run `SELECT thread_id, count(*), sum(length(payload))/1e6, max(length(payload))/1e6 FROM
tamoz_checkpoints GROUP BY thread_id ORDER BY 3 DESC LIMIT 10` on a real database before and after. A test: run a
20-step thread, assert the checkpoint row count stays at the retention number.

### 2. The channel tables have no index except their primary key (Medium)

**What is wrong.** `tamoz_comms_requests` is keyed by `request_id` only. `tamoz_comms_outbox` is keyed by
`delivery_id` only. Almost every read asks by surface, conversation, thread or status, so SQLite reads every row.
The whole database has only 12 hand-written indexes over 45 tables.

**Evidence.** Query plan lines from the scratch database (`SCAN` means every row is read):

| File:line | Plan |
|---|---|
| `comms_inbound.rb:142`, `comms_status.rb:154`, `:185`, `:192`, `:201`, `comms_store_rows.rb:80` | `SCAN tamoz_comms_requests` |
| `comms_history.rb:65`, `comms_requests.rb:40`, `:52`, `:71` | `SCAN tamoz_comms_requests` plus a sort in a temporary tree |
| `comms_requests.rb:85`, `comms_status.rb:81` | `SCAN`: the filter is `substr(request_id, 1, N) = ?`, which cannot use the key |
| `comms_outbox.rb:115`, `:121` (sweep of expired claims) | `SCAN tamoz_comms_outbox` |
| `comms_outbox_reads.rb:29`, `:41`, `:46`, `:66`, `comms_store.rb:117`, `comms_store_rows.rb:73`, `comms_history.rb:92` | `SCAN tamoz_comms_outbox` |
| `comms_decision_store.rb:58`, `:110` | `SCAN tamoz_comms_decisions` plus sort |
| `approval_decision_log.rb:160` | `SCAN tamoz_approval_mode_switches` plus sort |
| `thread_purge.rb:171` to `:209`, `thread_deletion_queries.rb:58`, `:66` | five scans per thread delete |

All paths are under `gems/tamoz-sqlite/lib/tamoz/sqlite/`. Timed on 50,000 synthetic rows per table:

| Query | Time |
|---|---|
| Count admitted requests of a surface (`comms_inbound.rb:142`) | 3.4 ms |
| Latest request of a thread (`comms_requests.rb:71`) | 2.5 ms |
| Pending outbox rows of a surface (`comms_outbox_reads.rb:29`) | 4.7 ms |
| Sweep of expired outbox claims (`comms_outbox.rb:115`) | 3.8 ms |

**Why it matters.** The gateway loop runs once a second (`gems/tamoz-comms-gateway/lib/tamoz/comms/gateway.rb:91`,
`interval_s: 1.0`) and the outbox reads and the sweep run inside it. At 50,000 rows that is fine: a few milliseconds
a second. The cost is linear, so at 1 million rows each of these is 50 to 100 ms, every second, per surface, and
each inbound message pays several of them. The only statements that delete from these tables are in
`thread_purge.rb:180-204`, which run when a whole thread is deleted. So for a live thread the rows only grow.

**Recommended fix.** Three indexes in the schema file, nothing else:
- `tamoz_comms_requests(surface_id, conversation_id, projection_state, created_at_ms)`
- `tamoz_comms_requests(thread_id, created_at_ms)`
- `tamoz_comms_outbox(surface_id, status, created_at_ms)`

For the two short-reference lookups, replace `substr(request_id, 1, N) = ?` with a range,
`request_id >= ? AND request_id < ?`, which uses the primary key. Leave the small tables alone.

**How to prove the fix.** Re-run `EXPLAIN QUERY PLAN` on the lines above. Each must say `SEARCH ... USING INDEX`.
A cheap permanent guard: a test that plans the gateway's per-pass queries and fails on the word `SCAN`.

### 3. One session per sub-agent task is cached for the life of the worker (Medium)

**What is wrong.** `gems/tamoz-agent/lib/tamoz/agent/worker_runtime.rb:773-774` stores a built session under the key
`['child', child.child_id]`. Nothing deletes it. `grep '@sessions.delete\|@sessions.clear'` over the agent gem finds
nothing. Line 1002 (`@sessions.select! { |key, _| key.is_a?(Array) }`) drops the per-profile sessions when the tool
source is retried, and keeps exactly these per-child entries.

**Why it matters.** A long-lived worker that delegates to sub-agents keeps one session object, with its tools and
bindings, per sub-agent task ever run. Memory grows without bound. I did not measure the size of one session, so I
cannot say after how many tasks it hurts.

**Deep dive.** The other caches in that class are bounded by the number of profiles (`@profiles` at line 885,
`@sessions[profile_id]` at lines 763 and 814), which is small. The worker's `@parked` hash (`worker.rb:83`) has a
delete at `worker.rb:1126`. `@ask_cache` (`worker.rb:1179`) is keyed by policy revision and grows only when the
policy is edited. So the per-child entry is the only one I found with no bound.

**Recommended fix.** Delete the entry when the child's request settles. One line, no new mechanism.

**How to prove the fix.** A test that runs two child tasks to completion and asserts the session table holds no
`['child', ...]` key afterwards.

### 4. About 37 SQL statements and 5 transactions per step (Low)

**Evidence.** Counted at the driver for one run of 6 nodes: 221 top-level statements, 28 `BEGIN IMMEDIATE` and
28 `COMMIT`. The count is the same for an empty state and a 2 MB state. Three reads repeat in every transaction,
28 times each, which is 84 of 221 (38%):
- the database clock (`gems/tamoz-sqlite/lib/tamoz/sqlite/wire.rb:15`),
- the lease row (`lease_operations.rb:195`),
- the thread's deletion marker (`lease_operations.rb:26`).

Other counts per run: 13 inserts into `tamoz_pending_writes`, 7 checkpoint inserts, 6 activation inserts.

**Why it matters.** Every commit forces a disk sync (`PRAGMA synchronous = FULL`, `connection_pool.rb:35`). On this
Mac the whole empty-state run took 8 ms, so a commit costs well under a millisecond here. On a server disk where a
real sync costs 1 to 10 ms, 28 commits are 28 to 280 ms for six trivial nodes. That is the number to watch.

**Recommended fix.** None now. The guard reads are the fencing rule doing its job, and they are indexed point reads.
If step latency on the target disk becomes a problem, the place to look is the number of commits per step
(a node's pending write and the step's checkpoint are separate transactions), not the statements.

**How to prove.** Run the same counting script on the target machine and read milliseconds per run at empty state.

### 5. The state is serialized about 6 times per step (Low)

**Evidence.** Same run, 0.41 MB state, 6 nodes: `JSON.generate` was called 97 times and produced 14.18 MB.
That is 35 times the state for the run, about 6 times per step. `JSON.parse` was called 38 times over 5.41 MB,
about twice the state per step. With every node appending a message: 102 calls, 22.8 MB.

**Why it matters.** Today it does not: 3.3 ms plus 2.4 ms of a 79 ms run. It is short-lived garbage, about 20 MB
per run at this size, and it scales with finding 1. Fixing finding 1 shrinks this too.

**Recommended fix.** No change now. I did not trace which call sites produce the six copies. If someone does, the
likely win is to serialize once per step and reuse the bytes for the row and for its digest.

### 6. The cheapest command loads 822 files (Low)

**Evidence.**

| Command | Wall time | Files loaded | Of which tamoz files |
|---|---|---|---|
| `bundle exec ruby -e 1` (floor) | 0.26 s | - | - |
| `require "tamoz/core"` | 43 ms | 95 | 51 |
| `require "tamoz/graph"` | 58 ms | 167 | 123 |
| `require "tamoz/sqlite"` | 184 ms | 411 | 250 |
| `require "tamoz/agent"` | 314 ms | 747 | 469 |
| `require "tamoz/agent_cli"` | 372 ms | 822 | 536 |
| `tamoz --version` and `tamoz --help` | 0.66 s and 0.67 s | 822 | 536 |

For `--version` the non-tamoz files include `regexp_parser` (82 files) and `json_schemer` (50), pulled in by
`gems/tamoz-harness/lib/tamoz/harness/result_kind.rb:3`, plus OpenSSL (13), `net/http` (9) and the YAML parser (36).
The autoloader is told to load everything at once in `gems/tamoz-core/lib/tamoz/core.rb:65` and
`gems/tamoz-graph/lib/tamoz/graph.rb:20` (`loader.eager_load`). The SQLite driver, gRPC and nokogiri are not loaded
by `--version`. That part is already lazy.

**Why it matters.** 0.4 s of pure loading on every command, and on every child process the command line starts.
It is a papercut, not a defect. It also sets the floor for every test file (finding 9).

**Recommended fix.** Move `require 'json_schemer'` from the top of `result_kind.rb` into the one method that
validates a schema. That removes about 130 files from every start. Leave eager loading on: it is the simple,
safe choice for a threaded worker, and core plus graph together cost only 58 ms.

**How to prove.** Re-run the table above. The file count for `tamoz --version` should drop by about 130.

### 7. The database gem loads gRPC and protobuf (Low)

**Evidence.** `gems/tamoz-sqlite/lib/tamoz/sqlite.rb:5` has `require "tamoz/stream"`, and
`gems/tamoz-stream/lib/tamoz/stream/gen.rb:3-4` requires `grpc` and `google/protobuf`. After
`require "tamoz/sqlite"`, the loaded list contains `grpc-1.83.0-arm64-darwin/.../grpc/structs.rb` and 24 files of
the stream gem. `require "grpc"` alone took 14 ms here.

**Why it matters.** Time is small. The point is coupling and memory: every process that opens the database carries
a large native networking library it never uses. I did not measure the memory.

**Recommended fix.** In the stream gem, require the generated gRPC code from the client that dials, not from the
gem's top file. The database gem needs only the stream gem's plain data types (`artifact_store.rb:6`).

### 8. Memory search rows are found by scanning the search table (Low)

**Evidence.** `gems/tamoz-sqlite/lib/tamoz/sqlite/memory_store.rb:385`, `:449` and `:463` run
`... FROM tamoz_memory_fts WHERE store_namespace = ? AND memory_id = ?`. The plan is
`SCAN tamoz_memory_fts VIRTUAL TABLE INDEX 0:`. A full-text table can only seek by a text match or by its row number.

**Why it matters.** Purging or counting one memory reads every memory's search row. Fine at hundreds; slow at
hundreds of thousands. Not timed, and I did not check how often these three statements run.

**Recommended fix.** Use the search table's row number: store it on `tamoz_memory_index` when the row is written
and delete by `rowid = ?`. Do this only if memory counts get large; otherwise note it and move on.

### 9. Start-up dominates a single test file; the gate is fine

**Evidence.**

| File | Wall time | Time inside the tests | Tests |
|---|---|---|---|
| `test/sqlite_checkpoint_test.rb` | 1.35 s | 0.18 s | 6 |
| `test/agent_durable_routing_test.rb` | 1.18 s | 0.29 s | 4 |

So 75% to 87% of the wall time of a single-file run is loading Bundler (0.26 s) and the gems. There are 428 test
files. The gate does not pay this 428 times: `Rakefile:254-260` starts one process per shard and requires every
file of the shard in it, and shards are balanced by recorded weights (`Rakefile:245-249`).

**Recommended fix.** None. Finding 6's change takes a slice off every single-file run.

### 10. The work-claim list query is fine

`gems/tamoz-sqlite/lib/tamoz/sqlite/request_inbox_rows.rb:111-128` reads the oldest open request of every thread.
Its plan scans the partial index `idx_tamoz_request_queue`, which holds only unfinished requests, then sorts.
Timed on synthetic rows:

| Finished requests | Open requests | Time |
|---|---|---|
| 1,000 | 1,000 | 0.40 ms |
| 20,000 | 1,000 | 0.35 ms |
| 100,000 | 2,000 | 0.92 ms |
| 20,000 | 20,000 | 7.4 ms |

Finished rows cost nothing. The cost follows the backlog only. No change needed.

### 11. Connection settings are fine

From `gems/tamoz-sqlite/lib/tamoz/sqlite/connection_pool.rb:23-48` and `limits.rb:28-40`: write-ahead log on,
`synchronous = FULL`, foreign keys on, 4 connections, busy wait 0.25 s, log folded back every 1,000 pages (about
4 MB), cache size left at SQLite's default (2 MB). `FULL` costs one disk sync per commit; `NORMAL` would skip it
and could lose the last commits on power loss. For a durability product `FULL` is the right setting. The price is
finding 4. In my runs the log file reached 3.3 to 4.1 MB before being folded back, as configured.

### 12. Canonical JSON and hashing speed are fine

On a 0.41 MB state: canonical JSON (`Tamoz::Core.jcs`) 1.36 ms, digest (`Tamoz::Core.digest`) 1.46 ms,
`deep_freeze` 0.35 ms, `deep_dup` 0.50 ms, plain `JSON.generate` 0.10 ms. The canonical form is 13 times slower
than plain JSON because it is written in Ruby, but a graph run calls it only 18 times and over 0.41 MB in total
(it covers what a node wrote, not the whole state each time). No change needed.

### 13. The idle pass sees only the first 50 sub-agent task records (Medium)

**What is wrong.** Every pass of the worker, once a second when idle, calls
`reconcile_child_requests(limit: @batch)` (`gems/tamoz-agent/lib/tamoz/agent/worker.rb:143`). The batch is 50
(`worker.rb:41`). That call lists sub-agent task records with `store.each(CHILD_TASKS, limit:)`
(`gems/tamoz-agent/lib/tamoz/agent/worker_runtime.rb:312-316`), and the list is
`ORDER BY h.key COLLATE BINARY LIMIT ?` (`gems/tamoz-sqlite/lib/tamoz/sqlite/store.rb:131-157`). The status filter
("is this task still active?") runs afterwards in Ruby (`worker_runtime.rb:1235`). Searching the agent gem for the
record name finds only reads and writes, no delete.

**Why it matters.** Two things follow.
- Cost: each idle second reads and decodes up to 50 records, most of them finished tasks, then runs one request
  lookup per active one (`worker_runtime.rb:1237`). Small, but it is work for nothing.
- Reach: once the store holds more than 50 task records, a task whose key sorts after the 50th is never looked at
  by this pass. This is the same shape as the first wave's "only the oldest 10,000 effects" finding.
  I did not reproduce it. I do not know whether another path also queues or settles a sub-agent task, so the
  effect is suspected, not proven.

**Recommended fix.** Delete a sub-agent task record once its result has been adopted by the parent, or keep the
active ones under their own key prefix so the list holds only live work. Either makes the 50-row window safe and
the idle pass nearly free. Pick whichever is less code.

**How to prove.** A test that stores 60 finished task records, then one new pending task with a key that sorts
last, runs one worker pass, and asserts the new task's request was queued.

## Numbers table

| What | Number |
|---|---|
| `bundle exec ruby -e 1` | 0.26 s |
| `require "tamoz/core"` | 43 ms, 95 files |
| `require "tamoz/graph"` | 58 ms, 167 files |
| `require "tamoz/sqlite"` | 184 ms, 411 files (gRPC and protobuf included) |
| `require "tamoz/agent"` | 314 ms, 747 files |
| `require "tamoz/agent_cli"` | 372 ms, 822 files |
| `tamoz --version` / `--help` | 0.66 s / 0.67 s |
| Schema | 45 tables, 12 written indexes, 38 automatic key indexes, 0 triggers |
| SQL statements found / planned | 280 / 267 |
| Statements whose plan has a scan or a temporary sort | 59 (about 30 on the channel tables) |
| State of 200 messages of 2 KB, canonical bytes | 406,029 |
| `Tamoz::Core.jcs` on it | 1.36 ms |
| `Tamoz::Core.digest` on it | 1.46 ms |
| `deep_freeze` / `deep_dup` on it | 0.35 ms / 0.50 ms |
| `JSON.generate` on it | 0.10 ms |
| 6-node run, empty state | 8 ms; 221 statements; 28 transactions |
| 6-node run, 200 messages | 74 to 86 ms; 2.52 MB of checkpoints |
| 6-node run, 1,000 messages | 359 to 476 ms; 12.65 MB of checkpoints |
| `JSON.generate` in the 200-message run | 97 calls, 14.18 MB, 3.3 ms |
| `JSON.parse` in the 200-message run | 38 calls, 5.41 MB, 2.4 ms |
| Canonical JSON in the 200-message run | 18 calls, 0.41 MB, 1.6 ms |
| Claim list query | 0.35 to 0.92 ms at 1,000 to 2,000 open; 7.4 ms at 20,000 open |
| Channel table scans at 50,000 rows | 2.5 to 4.7 ms each |
| Worker idle sleep | 1.0 s (`worker.rb:37`) |
| Worker stop watcher | 0.5 s (`worker.rb:42`) |
| Gateway loop | 1.0 s (`gateway.rb:91`) |
| Thread pool wait | 1 ms (`gems/tamoz-concurrency/lib/tamoz/pool.rb:8`; already reported by the first wave) |
| Stream request wait | 0.1 s (`gems/tamoz-stream/lib/tamoz/stream/situation_request.rb:921`) |
| Test file wall time vs test time | 1.35 s vs 0.18 s; 1.18 s vs 0.29 s |
| Test files | 428 |
| Worker batch size (sub-agent task window) | 50 (`worker.rb:41`) |

## Not checked (be honest)

- **Queries per second on an idle worker.** I read the idle pass (`gems/tamoz-agent/lib/tamoz/agent/worker.rb:130-137`:
  six steps, once per second) but did not start a worker and count its statements.
- **The real agent's state size.** Finding 1 is measured on a plain graph. I did not run the agent session, and the
  only local runtime database was empty, so I do not know how many bytes its graph state holds per turn.
- **Which call sites serialize the state six times per step** (finding 5). Counted, not traced.
- **Effect prepare and complete, session record reads, schedule scan, memory search under data.** Their plans were
  checked by the bulk script and showed no table scan (the effect census scan is already in the first wave's
  report), but I did not time them on filled tables.
- **Queries inside Ruby loops** (one query per item). Not searched.
- **Memory size** of one cached session (finding 3) and of the gRPC library (finding 7).
- **Event streams and queues without a cap.** Not searched.
- **nokogiri, model client libraries.** Only checked that `--version` does not load nokogiri.
- **Test timing breadth.** Only two files timed; a third I picked did not exist. Shard timings not measured.
- **Linux numbers.** Disk sync cost differs a lot between this Mac and a server; finding 4 needs a run there.
