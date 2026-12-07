# Agent Studio requests to the runtime — quality bar

**Task:** TZ-1..TZ-12 as decided 2026-12-07 · **Owner:** Ghassan · **Size:** L · **Set:** 2026-12-07 (before the change)
**Plan:** [STUDIO_REQUESTS_PLAN.md](STUDIO_REQUESTS_PLAN.md) · **Governing ADRs:** ADR-016, ADR-052, ADR-057, ADR-059,
ADR-063 · **Branch:** studio-runtime-requests

## 0. Outcome and fence

**Outcome:** a program on the agent node can submit a request under its own id, read its state and result, follow
every request change by cursor, cancel it, run it under the profile's skill and limits, receive a schema-checked
result, tell a drained or hung runtime, and back it up — through `tamoz` commands with versioned JSON.

**Not in scope:** Linux packaging; schema migrations; several result kinds; anything in the plan's "Not built".

**Owner decisions needed:** none open (all eight settled 2026-12-07).

## 1. Seam

| # | Question | Answer |
|---|---|---|
| 1.1 | Seams extended | `CheckpointStore` facade (requests), `request_inbox_transitions.rb:179` (one transition insert), `CommsRequests` cancel → request inbox, `WorkerRuntime#build_session` harness, `WorkContext::Settings`, `WorkTools#report_findings` pattern, `Profile::DocumentValidator`, `Adapter#backup`, `Worker#emit` |
| 1.2 | What already does part of it | idempotent enqueue; cancel stamp + watcher; skill preload (`settings.skill`); `LoopPolicy`; `FindingsReport`; online backup; `status --json` lists |
| 1.3 | Blast radius | enola baseline pinned on HEAD `5569b617` |
| 1.4 | Baseline + known-red | baseline pinned; known-red: none known (re-check before commit) |

## A. Safety and authority

| # | Property | Check | Status |
|---|---|---|---|
| A1 | A work-route model call counts against `model_calls` | worker budget test; mutation: drop `model.converse.` | PASS — `agent_budget_test`; mutation (drop `model.converse`) fails it |
| A2 | A changed skill under the pinned name refuses the session | profile/worker test; mutation: skip digest compare | PASS — `agent_profile_work_test`; mutation (skip digest compare) fails it |
| A3 | A cancel stamped before or during a queued request stops it with `cancelled_by_user`, with no channel configured | worker test; mutation: drop the watch | PASS — `agent_cli_requests_test` cancel test; mutation (drop the watch) fails it |
| A4 | A result document that breaks the schema is refused back to the model, never stored | work_tools test; mutation: skip validation | PASS — `work_loop_result_test`; mutation (skip validation) fails it |
| A5 | A schema outside the subset is refused at load | result kind test | PASS — `work_loop_result_test#test_a_schema_outside_the_subset_is_refused`, CLI config test |
| A6 | No gem reaches past another's facade; new storage reads are in the boundary registry | registry test + review | PASS — registry/source-audit tests re-pinned; reviewer to confirm |
| A7 | Change ids never repeat or skip across a thread purge | change feed test | PASS — `sqlite_request_changes_test` purge test |

## B. Function (plumbing; fixture models only)

| # | Property | Check | Status |
|---|---|---|---|
| B1 | `queue add --request-id` twice → one request; different input → refused | CLI test | PASS — `agent_cli_requests_test` |
| B2 | `result` returns state, reason, answer, report/result, usage, digest of that request's checkpoint | CLI test | PASS — `agent_cli_requests_test`, `agent_cli_investigate_test` (declared view) |
| B3 | `queue changes` returns every change once, in order, with `next` | CLI test | PASS — `agent_cli_requests_test` |
| B4 | profile `work` limits reach the work turn; `max_seconds: null` never ends a turn on time | session test | PASS — `agent_profile_work_test` |
| B5 | `drained`, heartbeat, `backup --timeout`, `schema` fields present | CLI/worker tests | PASS — `agent_cli_operations_test` |
| B6 | finding `confidence` accepted and optional | findings report test | PASS — `work_loop_investigation_test#test_a_finding_may_carry_its_own_confidence` |

## C. Evaluation

| # | Property | Check | Status |
|---|---|---|---|
| C1 | A real model returns a valid `view` for a sample request (go/no-go for TZ-6) | one real-model run, model named, n reported | PASS (go) — GLM-5.3-Flash via Z.ai, n=6: 5 returned a schema-valid view, 1 ended with a findings report; no invalid view stored |
| C2 | Report prompt change (TZ-8) does not regress report runs | report eval before/after, or BLOCKED with reason | BLOCKED — no report eval run; the change only adds an optional field to the report tool's schema |

## D. Gates

| # | Gate | Status |
|---|---|---|
| D1 | Touched test files, one per command | PASS |
| D2 | `rake ci` | PASS under UTF-8 except: dependency review (clean once committed) and a broken link in the owner's untracked `outreach/` |
| D3 | `rake ci_full`, both locales (schema change) | PASS with the D2 exceptions; C locale also fails Talk*/RulePromotion encoding tests, red at HEAD too (proved in a detached worktree); `test_slow`, `stream:proto:check`, `quality:architecture` run by name, green |
| D4 | `rubocop -a` on touched files; leftovers to a Haiku subagent | PASS |
| D5 | enola `diff_snapshot`: no new cycle or unintended coupling | PASS (two `dead-methods` candidates are CLI verbs dispatched by `__send__`) |

## E. Simplicity and standards — E1..E6 as in the template | PASS (reviewer: no boundary leak, no duplicated machinery; one-line why comments only)

## F. Honesty and records

| # | Property | Status |
|---|---|---|
| F1 | Report separates plumbing from the real-model result | PASS |
| F2 | Plan, READMEs, `limitations.md`, operations docs match | PASS |
| F3 | ADR-059 (schema 0028), ADR-057 (one cancel path), ADR-063 (skill digest) true; new ADR-065 for the declared result | PASS (`adr:validate adr:verify`) |
| F4 | Lessons recorded | PASS — a chat stop targets a paused turn whose row is `completed`, so a cancel stamp cannot filter on status (review log) |

## Review log

| Package | Findings | Resolution | Commit |
|---|---|---|---|
| all (one reviewer, whole diff) | H1 paused request read `paused` forever after its approval resumed under the decision id; H2 cancel of a paused request accepted but inert; M3 subagents inherited the declared result and pinned skill; M4 docs overclaimed `schema` on every `--json`; L6 heartbeat every 1 s idle pass; L7 plan claimed durable model-call events count converse; L8 `queue add` always said `queued`; L10 a result named `summary`; L11 stale `0027` references, gemspec/README deps, protocol bump note | H1: `result` follows a paused request to its resume (`:resume`/`:continue` before the next turn), test + mutation; H2: CLI refuses paused with `approve --deny`, test; M3: subagent harness drops `result`/`skill`; M4: docs narrowed; L6: heartbeat at most every 30 s (`heartbeat_interval:`); L7: plan corrected; L8: real state reported; L10: name refused; L11: fixed. Not built: L5 stamp/end race (a status check broke chat `/cancel` of a paused turn, whose row is `completed`; rare); L9 documented (`tool_calls` counts refused calls) | — |

## Loop log

| Iteration | Date | What changed | Rows moved | Still open | Next |
|---|---|---|---|---|---|
| 1 | 2026-12-07 | bar set | — | all | P0 |
| 2 | 2026-12-07 | P0–P5 built; docs, ADRs, manifest | A1–A7, B1–B6, C1 | C2, D, E, F | gates, review |
| 3 | 2026-12-07 | review fixes, gates, pins (holdout, oracle, trace) | D, E, F | C2 BLOCKED | commit |
