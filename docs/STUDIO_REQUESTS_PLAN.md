# Agent Studio requests to the runtime — design

Source: `tamoz-agent-studio/docs/design/requests-to-tamoz.md` (TZ-1..TZ-12), reviewed against `5569b617` and decided
with the owner on 2026-12-07. Bar: [STUDIO_REQUESTS_BAR.md](STUDIO_REQUESTS_BAR.md).

Every item extends a seam that exists; none adds a gem, a network interface or a plugin path.

## P0 — the `model_calls` budget counts work steps

`WorkerRuntime#budget_usage` and `Worker` count effects whose operation starts with `model.generate`. A work step is
`model.converse.work_step` (`SessionEffects#converse`), so a profile's `model_calls` budget never bound a work-route
turn. The budget count takes `model.generate.` and `model.converse.` operations; the worker's durable model-call
events still read only `model.generate.` (observability, unchanged).

## P1 — schema 0028

`0027.sql` is replaced by `0028.sql` (`CURRENT_VERSION = 28`); no upgrade path (ADR-059).

- `tamoz_requests` gains `cancellation_requested_at_ms` and `cancellation_observed_at_ms`; `tamoz_comms_requests`
  loses them. The request is what a cancel stops, so the stamp lives on it (TZ-4).
- `tamoz_request_changes(change_id INTEGER PRIMARY KEY AUTOINCREMENT, thread_id, namespace, request_id, to_status,
  created_at_ms)`. One row is written in the transaction that writes each `tamoz_request_transitions` row, at its one
  insert point. AUTOINCREMENT never reuses an id, and SQLite has one writer, so a reader that saw `change_id = n`
  has seen every change below it (TZ-3). A thread purge leaves its change rows: an id is a cursor, not a reference.

## P2 — requests through the CLI (TZ-1..TZ-4)

All in `tamoz-agent-cli` over the `CheckpointStore` facade; storage reads are registered in the boundary registry.

| Command | Seam |
|---|---|
| `queue add --request-id ID` | passed to `durable_runner.submit`; the enqueuer is already idempotent per (thread, request id). Without `--thread` a retry would land on a new thread, so `--request-id` requires `--thread`. |
| `result THREAD --request ID --json` | `fetch_request` → status, `checkpoint_id`, `response.graph_status`; `find(checkpoint_id)` → `verification` (answer, report, result) and `work_trace` (`TurnUsage.summarize`); model calls from the trace, tool calls from the turn's call signatures. `state`: `queued`, `running`, `paused`, `ended`. A `digest` over the document. |
| `queue changes --after N [--limit L] --json` | new `CheckpointStore#request_changes(after:, limit:)`; returns rows and `next`. |
| `queue cancel THREAD --request ID` | the cancel moves from `CommsRequests` to the request inbox (`CheckpointStore#request_cancellation`, `#cancellation_requested?`, `#mark_cancellation_observed`); the gateway's `/cancel` and this command call the same method. The worker watches the stamp on every request, with or without a channel. |

The request ends as a chat cancel does today: `terminal_reason: cancelled_by_user`, event `request.stopped`.

## P3 — the profile's `work` section (TZ-5, TZ-9)

```yaml
work:
  skill: {name: plant-analyst, digest: "sha256:…"}   # optional
  max_model_calls: 60                                   # optional, positive integer
  max_tool_calls: 120                                   # optional, positive integer
  max_seconds: null                                     # optional; null = no per-turn time limit
```

- Validated in `tamoz-agent-profile` (`DocumentValidator`), carried on `Fields#work`, inside the canonical digest
  (the digest already covers the whole document). It is not authority, so `authority_snapshot` is unchanged.
- `WorkerRuntime#build_session` merges it into the session's harness options (`skill`, `loop_policy`). A session is
  built per profile, so each agent version gets its own limits and skill.
- The skill's tree digest is checked against the skill catalog when the session is built; a mismatch or a missing
  skill refuses the session (fail closed, as ADR-063 does for a profile).
- `LoopPolicy` accepts `max_seconds: nil`; the call caps stay required. The profile's `wall_clock_seconds` budget
  remains the hard stop.
- The work route is documented as the supported route for queued and scheduled work (TZ-5.1).

## P4 — a declared result (TZ-6) and per-finding confidence (TZ-8)

`config.yaml`:

```yaml
harness:
  result: {name: view, description: "…when to return one…", schema: results/view.schema.json}
```

- One kind per runtime. `RuntimeDirectory` reads the schema file (inside the runtime directory, at most 64 KiB);
  `Harness::ResultKind` refuses a schema outside a provider-safe subset (`type`, `properties`, `required`, `items`,
  `enum`, `description`, `minimum`, `maximum`, `minItems`, `maxItems`, `maxLength`, `additionalProperties: false`;
  root `type: object`; no `$ref`, `oneOf`, `anyOf`, `allOf`, `not`, `patternProperties`).
- The tool `return_<name>` takes `{summary, <name>}` and is offered where `report_findings` is (a read-only turn
  with probes). `WorkTools` handles it like `report_findings`: last call of its step, checked with `json_schemer`,
  refused with the error back to the model, accepted as `verification` with `answer: summary`,
  `result: {kind, document, schema_digest}`, `terminal_reason: 'returned_result'`.
- `json_schemer` is already locked (via `mcp`); `tamoz-harness` declares it.
- TZ-8: a finding may carry `confidence` (`low|medium|high`); the report tool's JSON gains the optional field.

## P5 — operations (TZ-7.2, TZ-10, TZ-11, TZ-12)

- `status --json` gains `drained`: no `pending_work`, no `paused_approvals`, no `blocked_effects`. The replacement
  procedure goes in `documentation/operations/operations.md`.
- The worker emits `worker.heartbeat` once per idle sleep (each poll pass that found no work), with `processed`.
- `tamoz backup DEST [--timeout S]` → `Adapter#backup(destination, timeout:)`; the docs example is corrected; the
  operations page lists what else a runtime directory holds (config, profiles, skills, results schema).
- Every JSON document of `queue`, `result`, `status`, `backup` and every worker event carries
  `schema: "tamoz.<name>.vN"`. One page lists these outputs; before 1.0 any release may raise `N` (ADR-059).

## Not built (deferred)

Linux packaging (owner, 2026-12-07); migrations between schema versions (ADR-059, 1.0); several result kinds.

Deviation from this plan: enqueue already writes a `queued` request transition, so every request's first change
is `queued` with no extra code; the result tool reuses `report_findings`' `summary` description.
