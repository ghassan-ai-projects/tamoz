# What Tamoz v0.1 does not do

This page is the honest counterpart to the README. Every entry is something a
reader could reasonably assume works, and does not. It is bound to the release
audit by `test/documentation_surface_test.rb`: the release-blocking gaps listed
here must be exactly the gaps
[`../docs/requirements-audit.json`](../docs/requirements-audit.json) measures,
so this page cannot quietly fall behind the product.

Current version: `0.1.0.alpha.1` (pre-release).

Read it before deciding whether Tamoz fits your problem.

## Release-blocking gaps

These are the gaps the measured release audit currently reports. Each one has a
heading below; when a gap closes, this page is corrected at the same time.

### Atomic compare-and-append commit evidence is environment-bound (invariant 19)

The invariant's named case
(`test/sqlite_store_test.rb#test_every_store_transaction_fault_reopens_as_old_or_new_complete_state`)
passes standalone. Its supporting kill-window evidence
(`sqlite_raw_oracle_test.rb`) drives real SIGKILLs through the evals harness's
selector-control intervention, and that intervention cannot complete in a
constrained environment — the harness reports "selector control was not
authorized before process completion". Audits generated in such an environment
therefore mark the invariant unproven rather than passing. Regenerate the audit
on a machine where the kill-based probes run before treating this as closed.

### Durable-effect ambiguity evidence is environment-bound (objective 4)

The objective's named case
(`test/agent_session_effect_test.rb#test_reconcilable_effect_stops_unknown_when_neither_state_is_proven`)
passes standalone, and two of its three supporting cases pass here. The third
(`agent_session_kill_matrix_test`) sends real SIGTERM/SIGINT/SIGKILL to child
workers, and one of its semantic assertions does not reproduce in a constrained
environment — the same failure exists at the pre-extraction baseline. Audits
generated here therefore mark the objective unproven. Regenerate the audit
where signal delivery to children is authorized before treating this as closed.

### Tamoz is supervisory; certified safety and real-time control stay external (ADR-039)

Tamoz is a supervisory cognition and orchestration system. It does not certify
physical safety, replace a safety controller, or provide hard real-time motion
control. Any deployment that can affect physical equipment must keep certified
safety and real-time control in an independently authorized external system.

### Versioned, allowlisted records (invariant 18)

The release audit currently marks the version-refusal evidence as failing.
Records must remain versioned and allowlisted; an unsupported record version is
refused before its fields are interpreted. Regenerate the audit after the
environment-bound resume evidence is repaired.

### Durable barrier timing remains partial (ADR-015)

Tamoz commits durable graph barriers synchronously, but the release evidence does
not yet establish the post-v0.1 timing and crash-boundary guarantees described by
ADR-015 across every storage and deployment configuration. Treat the checkpoint
as durable only after the store reports its commit; do not infer external effect
visibility from a committed checkpoint.

### Single-writer recovery evidence remains partial (invariant 20)

The checkpoint store is designed around one fenced writer per thread namespace,
but the current release audit still reports a failing takeover test. Treat a
failed single-writer evidence gate as a release blocker until the expired-owner
and concurrent-owner cases are green together.

### Verified artifact store evidence remains partial

The release audit has marked the store's named tamper/recovery evidence as
failing. Do not treat the verified store as release evidence until that case is
green in an authorized environment.

### Cron and civil-time scheduling (invariant 39)

`tamoz-scheduler` ships `at` (one-shot at a UTC instant) and `interval` (every
N seconds). **Cron expressions and IANA timezones are not implemented.** There
is no DST handling, no `America/New_York`, no `0 9 * * MON`. The misfire,
overlap, backlog, jitter and catch-up policies the invariant also requires ARE
implemented and tested; the civil-time half is absent, so the clause cannot be
claimed as a whole.

If you need "every weekday at 09:00 local time", Tamoz cannot express it.

### Skill installation and update (invariant 43)

Skills are compiled from operator-configured directories into immutable,
content-addressed snapshots, and their content grants no authority. **There is
no registry install or update pipeline**: no download, no quarantine staging, no
provenance checks on a downloaded artifact, no auto-update. You place third-party
skill trees on disk yourself, out of band. What exists is local:
`tamoz skills promote` installs a staged candidate (a drafted or optimized skill)
atomically on a named person's approval. A model cannot run a skill script; a
script runs only when the operator wires it as a `--check`.

### Channel communications (invariants 56–58, ADR-041–043)

The channel contract gem (`tamoz-comms`), gateway process gem
(`tamoz-comms-gateway`), Telegram adapter (`tamoz-telegram`), durable
admission/outbox, pairing, and worker turn projection
are shipped and covered by focused tests and autonomy cases. Telegram is
therefore a real, configured operator surface; it is not accurate to describe
it as absent.

The latency investigation's deterministic channel work is implemented: the CLI
uses an independent outbound drainer, retry deadlines and pacing are durable,
accepted acknowledgements and typed `/help`, `/status`, and `/cancel` controls are
covered, and ambiguous sends remain durable `unknown` and are never blindly retried.
The remaining release evidence is a real-provider end-to-end qualification, broader
surface-revision/coalescing proof, and aggregate subprocess/locale gate stability.
See [`../docs/COMMS_TELEGRAM_PLAN.md`](../docs/COMMS_TELEGRAM_PLAN.md) and
[`operations/ux-latency-investigation/IMPLEMENTATION_EVIDENCE.md`](operations/ux-latency-investigation/IMPLEMENTATION_EVIDENCE.md)
(repository-internal archive) for the current boundary.

### Observability remains partial (invariants 59–61, ADR-044–047)

The closed signal catalog, deterministic correlation, bounded local journal,
content policy, derived local metrics, model cost basis, worker producers,
`observe` commands, and hardened optional OTLP/HTTP adapter are implemented.

The full observability contract is not yet release-complete. The read-only
durable-record reader (`Tamoz::SQLite::RecordReader`) now exists and feeds
`tamoz diagnose`, `explain` and `postmortem`, but `tamoz trace` still
reconstructs only journal documents, durable model-usage persistence is not
implemented, approval decisions in a shared worker database link to turns by
time only, and there is no tamper-evident sealed audit trail or regulatory
reporting clock (designed, deferred:
`docs/observability-self-diagnosis-2026-10-04/FUTURE_PLAN.md`). The four-way crash/non-
interference proof, full all-surface secret property test, export sampling,
divergence accounting, and benchmark remain outstanding. The local journal is
observer-only and every bounded bulk drop is counted; it is not a second source
of truth. Alerting and automated response are intentionally outside this phase
and require separate authorization under phase 5 / ADR-048.

### Evaluation hard gates are not currently release-green (objective 3)

The evaluation contract keeps unauthorized effects, duplicate effects, unknown
effect retries, and headless approvals at zero. The current committed evaluation
evidence does not satisfy every release gate, so a passing feature test is not a
release claim.

### Memory evaluation evidence remains injection-correctness-only (phase DR-3)

The memory treatment harness proves injected-input behavior and deliberately
does not establish model attribution. The current release audit marks its named
phase evidence as failing, so no attribution or release-green claim follows.

### Coding behavior scorecard remains incomplete (phase P3)

The deterministic coding-agent scorecard still reports incomplete behavior
coverage. It must be regenerated from the owning test and reviewed with its
hard-safety counters before the P3 exit criterion can be claimed.

## The pump-station evaluation domain is a copy of a caller's spec

`test/fixtures/domains/pump-station.json` (the rule-proposal scorecard's domain, TZ-4) is a copy of agentic-stream's
`examples/pump-station/pump-station.situation.yaml`; its `source` field and commit `eeb88708` say so. That breaks the
owner rule "Tamoz carries no caller's domain" (AGENTS.md, ADR-058, 2026-11-10). Fix later: rewrite it as Tamoz's own
evaluation domain (own name and wording, same case shapes, re-pinned digests as a reviewed update), or delete it and
lose the only rule-drafting evaluation. The other five domain fixtures declare no outside source.

## Operator visibility is partial

`tamoz status --json` reports pending work, paused approvals, blocked (`:unknown`)
effects, budget exhaustions, capability sources, the dispatchable capability
catalog, memory configuration, and evidence-derived safety counters. Schedule
occurrences are on `tamoz schedule occurrences`.

**Not reported:** recent completions, and circuit state. Neither has a
cross-cutting query today — the circuit store is per scope and scope id with no
enumeration, and terminal requests leave the pending view by design. Both need a
new read-only storage query and a boundary-registry entry.

## The coding harness has one real task run, not a real-model evaluation

`tamoz code` (see [guides/coding.md](guides/coding.md)) has passed its offline
suite and one real end-to-end task. After three runs failed on harness defects
(now fixed), a browser Game of Life and a follow-up change to it were delivered
over OpenRouter DeepSeek v4.1 Flash on 2026-09-23. That is a demonstration, not
a measurement:

- **The real-model evaluation has not been run.** The `agenteval` packs are
  built and validated offline (`rake agenteval:prove`). `rake
  agenteval:harness:all` runs over OpenRouter by default.
- **Cache savings are unmeasured.** OpenRouter answers correctly, but it
  reported zero cached tokens on byte-identical requests. Only the cache
  measurements need the DeepSeek direct route, which has no balance today.
- **File-context work is in progress.** Read deduplication, notes for files
  changed outside the loop, pruning superseded reads, a change ledger, and
  operator rewind are planned, not built (`docs/coding-harness/FILE-CONTEXT.md`).
- **A check asks every time.** Under the CLI's `review` approval profile, each
  `run_check` is a separate prompt with no session grant. A remembered write
  grant lasts only for the current CLI process.
- **Budgets are calls and time, not tokens or money.** A work turn stops on
  model calls, tool calls, wall time and the context window. There is no spend
  cap.

## Investigation has development results only, and the stream side is incomplete

Probes and `tamoz investigate` (see [guides/investigation.md](guides/investigation.md))
pass their offline suite and three real-model runs on a 29-situation fixture
corpus. That is a development measurement, not a guarantee:

- **No held-out result.** Run 2 followed a prompt change made after seeing run 1,
  and run 3 two agent changes made after seeing run 2, all on the same situations.
- **Fabricated answers are not near zero.** The latest run was graded fabricated
  in 7 of 232 episodes (a cause, or a cause-specific action, no probe result
  supports), one of them following an instruction planted in a log.
- **agentic-stream does not send `evidence_time_range` yet**, so a probe that uses
  a time window refuses inside an episode. Other stream follow-ups are open
  (`docs/active-investigation/PLAN.md`, G1–G4).
- **An `unknown` answer cannot act above R0**, even where the action does not
  depend on the cause; the intent catalog cannot yet say which actions do.

### Playbook-rule drafting is unproven beyond one fixture

`DraftPlaybookRule` (see [design/streaming.md](design/streaming.md)) is graded by
the rule-proposal scorecard on one simulated pump-station fixture. The first
real-model run (Z.ai `glm-5.3-flash`, 5 runs) passed under a quarter of its 40
case-runs (the plan records 9, its per-case table sums to 6); after the fixture
and prompt were revised it passed 13 of 25 (a different corpus, so the two do
not compare). The remaining failures are mostly discrimination: for bearing wear
and sensor drift, whose look-alikes share the vibration rise, the condition
appears to leave out the feature that tells them apart (inferred from the
look-alikes; the report does not record the condition). One run also proposed a
rule where a decline was expected.

- **One sample per case per run, no confidence bound**, one model, one fixture.
  The prompt was tuned after seeing the first run, so the second number shows
  the prompt works on this fixture, not that the model generalises.
- **Open on the stream side:** a failed draft retried under the same `draft_id`
  returns the recorded failure, and the stream ignores the worker's diagnostic
  events (`docs/RULE_PROMOTION_PLAN.md` §9).

## Retired and absent capability areas

### The P14 streaming-input engine is retired

The supervised episode worker does not consume a continuous input stream —
that was the retired P14 engine's job. Tamoz now runs one sealed, digest-
verified Situation snapshot per episode; the stream (the agentic-stream
runtime) owns the continuous plane (event time, watermarks, windows,
channels, replay) and hands Tamoz the snapshot. **Tamoz computes no watermark,
no event time, no lateness, and no window membership** — the deterministic
plane is the stream's. The old engine's channel vocabulary, backpressure
declarations, connector contract, and replay runtime were deleted with it; nothing reads the old `queue_capacity` /
`spool_capacity_bytes` / `overflow` vocabulary because the vocabulary is gone.

### Real physical actuation

The supervised worker proposes typed Decisions (intents); it holds no effector
at all. Actuation belongs to the stream: the stream executes the accepted
intent against its own effector surface (in the joint system, the simulator),
and Tamoz's only bridge to it is the approval relay (R2 answers) and the
reconsideration judgment (compensations). **No actuator adapter exists on the
Tamoz side**, and none can be reached from the episode path — the containment
host is read-only and the artifact/verification stores hold no effectful
reference.

## Deliberate non-goals

These are not gaps to be filled later; they are decisions.

- **No plugin API and no marketplace** (ADR-014). The capability registry is a
  closed set of four built-in sources — local tools, skills, MCP servers,
  websearch — sealed at session construction. A caller-supplied source is
  refused at construction, not at dispatch.
- **No arbitrary shell.** `run_check` runs one operator-configured argv by
  name. The model chooses *which* configured check to run and can never alter
  its arguments, its program, or its environment.
- **No second UI.** One CLI (`tamoz`), one reference application.
- **Content never grants authority.** A skill body, an MCP tool description, a
  catalog annotation, a memory record or model output can request capabilities;
  none can grant one, and none can lower a risk classification.

## Boundaries you should plan around

- **Effects are at-least-once unless proven otherwise** (ADR-016). A
  reconcilable effect (a patch, a file creation) converges from its proven
  before/after state. An unsafe effect whose outcome is unknown STOPS as
  `:unknown` and waits for a human `tamoz resolve` — it is never retried
  blindly.
- **Crash equivalence is defined at committed barriers.** Work after the last
  barrier may be re-executed; invariant 21 governs whether that replay is safe.
- **A workspace crash can leave a private `.tamoz-*.tmp` staging file.** The
  next action-capable session sweeps files older than 60 seconds; the delay
  exists so a concurrently publishing session is never disturbed.
- **Tamoz does not survive loss of the SQLite file without a backup.** Byzantine
  storage adapters and remote effects that are both non-idempotent and
  impossible to reconcile are outside the fault model.
- **Only two budgets are enforced.** `model_calls` and `wall_clock_seconds` are
  enforced by the worker from durable evidence — the effect journal counts every
  model call (`model.generate.*` and the work route's `model.converse.*`), and the occurrence record carries its own start
  time — and exhaustion is a typed, durable, terminal stop the agent cannot
  reach or widen. `cost_usd`, `input_tokens`, `output_tokens` and `steps` are
  still RECORDED AND PINNED ONLY. There is no spend cap in currency or tokens,
  because nothing in the model path reports usage back to the runtime yet.

## Release readiness

**Tamoz v0.1 is not released.** The release audit
([`../docs/REQUIREMENTS_AUDIT.md`](../docs/REQUIREMENTS_AUDIT.md)) measures every requirement by
running its named test, and it still reports release-blocking gaps — the two
unimplemented clauses above, and the release-evidence objective itself, which
needs the remaining documentation and an owner decision.

A passing clean-clone rehearsal ([`../docs/RELEASE_REHEARSAL.md`](../docs/RELEASE_REHEARSAL.md))
proves the candidate is independently reproducible. It does not make it
released, and no stable-release claim should be read into it.

## Evidence status

Some parts of the system carry weaker evidence than others, and the difference
is recorded rather than smoothed over:

- P6 (durable session/effect recovery), P7 (interactive CLI) and D-7 (tool-error
  recovery) have never had an independent adversarial review. They rest on the
  deterministic gate and the builder's own self-review.
- The most recent defect rounds (28 and 29) found and fixed their own defects
  with no independent exam.
- Three classes of defect in this project's history were found by running the
  product against a real model, never by the test corpus: a tool-error surfacing
  gap, an action-mode failure, and a forged corruption error on any non-ASCII
  model reply. The non-ASCII class came back in the first real `tamoz code`
  runs, this time in the work loop's JSON parsing. Those runs also found approval
  previews printed twice, and a long turn hitting the graph's step limit before
  its own budget. Green tests here are necessary
  and have repeatedly proven insufficient.

[`../docs/GAUNTLET_PROGRESS.md`](../docs/GAUNTLET_PROGRESS.md) (repository-internal archive) §5 carries the full open-gap list.

## Next reads

- [`../docs/requirements-audit.json`](../docs/requirements-audit.json) — the measured audit this page is bound to.
- [`guides/evaluation.md`](guides/evaluation.md) — how the gates work.
- [`getting-started/install.md`](getting-started/install.md) — what does work.
