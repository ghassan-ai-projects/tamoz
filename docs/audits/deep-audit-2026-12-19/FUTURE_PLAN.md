# Deep audit fixes — what was left for later

Written 2026-12-20, beside [QUALITY_BAR.md](QUALITY_BAR.md). Batch one fixed the small, confirmed findings. This page
lists what was held, dropped or found on the way. Nothing here is built. Items marked **owner** need a decision before
any code.

## 1. Held: needs the owner's yes

| # | Item | Why it waits | Where the work is |
|---|---|---|---|
| 1 | The work loop tries again after a "too many requests" (429) or "service unavailable" (503) answer (report 16, finding 1) | The model boundary decision (ADR-048) says the transport does not retry a received failure. The episode path already retries these two statuses, so the record and the code disagree today. | Commit `259b274d` on branch `audit-fix/p5`, with tests. A stop during the wait keeps sending; plain `generate` still sends once. |
| 2 | Search and glob skip the credential-file deny rule (report 04, finding 1) | Needs a new option on `Toolbox.new` and wiring in four callers in other gems: a cross-gem interface change. | Not built. Callers: `cli_session_builder.rb`, `worker_runtime.rb`, `agent.rb:64`, `subagent_apps.rb:80`. |
| 3 | A reconciled "completed" effect stores no result (report 01, finding 1) | The kernel never hands the result to the journal. Needs `EffectJournal#reconcile(..., result: nil)` and the kernel passing `result: recovered`. A human `resolve(status: :succeeded)` has the same gap. | Not built. |
| 4 | No three-attempt limit on the SQLite path (report 01, finding 6) | The limit lives in the kernel gem, which the SQLite gem does not depend on. Needs a shared constant in the core gem. | Not built. A probe was granted attempts 1 to 5. |
| 5 | A refused Telegram reply (HTTP 400 or 403) is recorded as failed (report 05, finding 4) | Needs a new public error in the comms facade and a new outcome on `Comms::Transport#deliver`. | Not built, about ten lines. |
| 6 | The self-improvement gem uses the profile gem without declaring it (report 10, finding A1) | The gem's README says this is deliberate. Declaring it changes `Gemfile.lock` and the pinned benchmark protocol digest. Loading the gem alone raises `NameError`. | Commit `23687117` was reverted by `46110b59`. |
| 7 | A step that cannot be merged (report 03, finding 12) | The fix contradicts invariant 8 and three existing tests. | Prototype patch only, not in the repository. |
| 8 | A crashed tool server is never started again; a dead server is reported as an argument error (report 12, findings 1 and 5) | `docs/P10_MCP_PLAN.md` line 191 and `docs/DR2_DURABLE_CIRCUIT_PLAN.md` sections 4 and 5 decide today's behaviour, and two tests pin it. | A five-line "start a dead local server again" prototype passed its own test and broke those two tests. Not committed. |
| 9 | The schedule fix keeps the newest due times, not the oldest (report 05, finding 1) | Merged, but it reverses a test that pinned "keep the oldest". Confirm the choice. | Commit `d723a1f4`. One line to undo. |
| 10 | `Approval::Request` has a new required field, `workspace_root` | A public value object changed. Every caller uses `Engine#build_request`, which did not change. Confirm. | Commit `eb2d5fea`. |

## 2. Dropped, with the reason

- **A separate retry list for server errors 500, 502, 504 and 529** (commit `1fed8bcd` on `audit-fix/p5`): more
  machinery than the finding needs.
- **Catching non-standard errors in the thread pool** (commit `af503649` on `audit-fix/p2`): with it, the live worker
  silently drops a script error and picks the same request again on every poll. It needs `Worker#advance_thread` to
  catch the error and a test first.

## 3. Found on the way, not fixed

Channels and scheduler
- Replies waiting during a network outage are marked "unknown" and lost. A send that never connected could be tried
  again.
- The gateway's `start` is not tried again after a network failure.
- The "replay" misfire policy stops after `misfire_limit` runs. No command-line path sets that limit.
- A reply to a clarification question has no size check.

Graph and pool
- Two paused children on the single-child `call` path get the same answer.
- The join rescue (report 03, finding 5) is weaker than the audit wrote.

Approval and file tools
- A session write grant has one corner: a workspace folder named like the first part of an outside absolute path.
- The check runner can leave a background process running. Process groups are not built.
- A target with a NUL byte raises `ArgumentError` in `build_request`. What the session then does was not traced.
- The approval decision record says "argv-aware grant keys"; the write key is verb plus folder.

Effect journal
- The effect count reads the newest 10,000 effects across all threads. A thread's count can still under-read once
  10,000 newer effects from other threads exist, and the status command can then miss an old unanswered effect and say
  "drained". The real fix is a per-thread, per-status query behind the store facade: `effect_census(limit:, thread_id:)`
  with callers at `worker_runtime.rb:428`, `worker.rb:1347`, `comms_request_facts.rb:67,71` and
  `cli_worker_commands.rb:491`. This changes a cross-gem interface (**owner**).
- The same query is slower on a very large database: about 350 ms against 45 ms at 200,000 effects. Ordering by row id
  measured 20 ms.

Evals
- A run with a fired safety gate still becomes the next run's comparison point (`scoreboard.rb:292`). Only the manual
  append script can reach it; publishing already refuses.
- `metrics.rb:191`: an average of nothing is 0.0. `scoreboard.rb` `axis_score` has the same default.
- Six scripts (`script/benchmark_openclaw_*`, `script/benchmark_comms_run`) cannot start without `bundle exec`: their
  load path omits `gems/tamoz-agent-kernel/lib`. Five command tests are red under plain `ruby -Itest` for this reason,
  on unchanged main too.
- `script/benchmark_run` and `script/benchmark_openclaw_run` do not catch the new `KeyError`; they stop with a stack
  trace that names the cell.

Tool servers
- Structured content with colliding keys is now dropped and marked "truncated". It fails closed and is rare.
- The structured part of a tool result keeps its own budget, equal to the text budget.

Docs (a second pass on 2026-12-20 corrected the compatibility page, the four gem maps, the gate descriptions, the
Ruby range claim, the contributor guide and the agenteval gate list; what is left:)
- `documentation/overview/compatibility.md:14` lists `LC_ALL=C` as a supported locale. Measured: 18 tests error under
  `LANG=C` (talk eval tests and one authority test), on unchanged main too. Either fix those tests or change the claim
  (**owner**).
- The same page's opening says every row is "checked by CI and by the release audit". No check was found for that.
- `documentation/governance/quality.md` says both locales give identical assertion totals. They do not today (35,033
  against 34,884), and no task enforces it.
- Dated plans still show the old behaviour and were left as history: an option after the verb in
  `docs/one-setup-2026-10-09/QUALITY_BAR.md:17`, `docs/active-investigation/PLAN.md:234`,
  `docs/active-investigation/QUALITY_BAR.md:55`, `docs/observability-self-diagnosis-2026-10-04/PLAN.md:80` and
  `docs/coding-harness/PLAN.md:221`; the old 8,192-byte message limit in
  `docs/openclaw-chat-study/03-tamoz-current-state.md:288`; a folder search that raises on a non-text file in
  `docs/GAUNTLET_PROGRESS.md:406`.
- `.agent/rules/testing.md:34` names `script/generate_legacy_session_fixture`, which no longer exists.
- No doc describes these changed behaviours at all: the schedule limit, the approval path and grant rules, the file
  tool faults, the model transport error, the effect journal checks, the tool server limits.

## 4. Red on unchanged main, not from this work

- `test_harness_loads_context_engine_and_core_only` in `test/dependency_isolation_test.rb`: the harness gem loads
  `json_schemer`, which loads `net/http` (`gems/tamoz-harness/lib/tamoz/harness/result_kind.rb:3`).
- `gems/tamoz-evals/test/comparison_executor_test.rb` and `scoreboard_cli_test.rb`: the load-path cause above.
- `test/documentation_test.rb` fails on the untracked `outreach/research/03-pilot-readiness-barriers.md`, which has a
  `file://` link.

## 5. Not in batch one by design

Budgets checked before the turn, the profile cache, a second pipeline job for slow tests, the stream worker's
development port, and the eval statistics redesign. See the bar's "Not in scope".
