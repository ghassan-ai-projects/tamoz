# Tamoz deep audit — 2026-12-19

Branch `studio-runtime-requests`, commit `3480d039`. Version in the code: `1.0.0.rc.1` (first release candidate).

This folder holds sixteen reports. Each one covers one area of the codebase and goes deep on every finding: what is
wrong, the file and line, a failure story, how the code path works, the simplest fix, and a test that would fail today.
This page is the summary. Read it first.

## How the audit was done

- Nine auditors worked in parallel, one per area, plus one lead on architecture. All were read-only on the code.
- A second wave of six then covered what the first wave had not read (the stream worker and voice, the tool-server
  client, the file tools, the path that talks to the model), measured performance, and independently tried to
  disprove fourteen of the high findings.
- Every finding names a file and line. Most High findings were reproduced with a small throwaway script that calls
  the real code. The scripts are not in the repository.
- The lead then re-read the code behind the most serious findings. Those are marked "re-checked" below.
- Nothing was fixed. No commit was made. The only files added are the seventeen in this folder.

Not done: the everyday gate (`rake ci`) and the complete gate (`rake ci_full`) were not run. No real model was
called. The Go stream service lives in another repository and was not read.

## The reports

| # | Report | Area | Findings |
|---|---|---|---|
| 01 | [Durability and the effect journal](01-durability-effect-journal.md) | SQLite stores, effect receipts, leases, recovery | 13 |
| 02 | [Agent runtime](02-agent-runtime.md) | Worker, sessions, budgets, stops, pinned authority | 13 |
| 03 | [Graph, concurrency, core](03-graph-concurrency-core.md) | Graph engine, thread pool, cancellation | 12 |
| 04 | [Security](04-security.md) | Approval policy, file and shell tools, web reader, tool servers | 12 |
| 05 | [Comms, stream, scheduler](05-comms-stream-scheduler.md) | Telegram, gateway, voice, stream client, schedules | 10 |
| 06 | [Evals and benchmarks](06-evals-benchmarks.md) | Graders, statistics, committed evidence | 13 |
| 07 | [Tests and gates](07-tests-and-gates.md) | Test suite, rake gates, the CI pipeline, linter | 12 |
| 08 | [Memory, context, healing, command line](08-memory-context-healing-cli.md) | Memory, prompt assembly, self-healing, tracing, CLI | 16 |
| 09 | [Docs, packaging, hygiene](09-docs-packaging-hygiene.md) | Both doc trees, decision records, gemspecs, changelog | 16 |
| 10 | [Architecture and gem boundaries](10-architecture-and-gem-boundaries.md) | Gem graph, duplicates, dead code | 11 |
| 11 | [Stream worker and voice](11-stream-and-voice.md) | The worker that serves the Go stream service, the voice channel | 8 |
| 12 | [Tool servers, skills, harness](12-tool-servers-skills-harness.md) | The client for external tool servers, tool-call parsing | 9 |
| 13 | [Performance and resources](13-performance-and-resources.md) | Measured: start-up, SQL plans, per-step cost, memory growth | 13 (4 say "fine") |
| 14 | [Independent re-check](14-independent-recheck.md) | A fresh checker tried to disprove fourteen high findings | verdicts |
| 15 | [Skills, tools, research](15-skills-tools-research.md) | File patch, read, search and check tools (skills and research barely read) | 6 |
| 16 | [The model path](16-model-path.md) | Provider errors, retries, cut-off and empty answers, usage counting | 9 |

Reports 01 to 13, 15 and 16 hold 169 findings: 2 critical, 41 high, 70 medium, 54 low and 2 notes. Two findings appear in two reports
(the 10,000-row limit, and the docs-only pipeline skip); they are counted once below.

## Fix these first

Each line is one finding in plain words. "Re-checked" means the lead read the code and agrees.

### Critical

1. **A repeating schedule stops for good after its 50th run, with no error.** The scan always counts from the
   schedule's start time and keeps the first 50 run times, which have all run already. An hourly schedule dies after
   about two days. Report 05, finding 1. `gems/tamoz-scheduler/lib/tamoz/scheduler/fire_calendar.rb:69-76`,
   `gems/tamoz-sqlite/lib/tamoz/sqlite/schedule_store.rb:240`. Re-checked. Small fix.
2. **The CI pipeline never runs the 45 slow and serial test files.** These hold the crash tests, the SQLite checks,
   packaging, tool servers, the worker and the command line. The pipeline runs only the everyday gate. A break in
   durability can reach `main` with a green pipeline. Report 07, finding 1. `.github/workflows/ci.yml`, `Rakefile:546`.
   Re-checked.

### High — wrong behavior a user can hit

3. **One long Telegram message in Chinese, Japanese, Thai or Hindi freezes the bot for everyone.** The size limit is
   8,192 bytes, Telegram allows 4,096 characters, and one bad message fails the whole batch forever. Report 05,
   finding 2.
4. **A normal network blip stops every channel and exits the process.** Only four network errors are treated as
   temporary; "connection refused", "no DNS" and TLS errors are not. Report 05, finding 3.
5. **A reply Telegram refused is recorded as "maybe sent" and is lost.** Report 05, finding 4.
6. **Budgets are checked only after the turn has run.** The finished answer is then thrown away, and the thread keeps
   spending on later turns. Report 02, finding 1. `gems/tamoz-agent/lib/tamoz/agent/worker.rb:693-702`. Re-checked.
7. **The model-call count reads only the oldest 10,000 effects of the whole database.** Effect rows are never pruned.
   On a long-lived database the budget, the "drained" status and model-call reporting silently stop being true.
   Report 01, finding 7 and report 02, finding 2. `gems/tamoz-sqlite/lib/tamoz/sqlite/checkpoint_store.rb:87`.
   Re-checked (the limit).
8. **Time spent waiting for a person's approval counts against the profile's time limit.** The separate work-turn
   limit already restarts when the approval is answered. Report 02, finding 3; narrowed by report 14, claim H.
9. **Reading back a saved long tool output saves it again, so the model can never read it.** The read-back tool is
   missing from the list of tools whose output is passed through. Report 08, finding 1.
   `gems/tamoz-agent-session/lib/tamoz/agent/work_gate.rb:13`. Re-checked.
10. **Options typed after the verb become part of the task text.** `tamoz ask fix it --allow-changes` sends the flag to
    the model as words, and `tamoz ask --help` starts a real model turn. Report 08, finding 2.
11. **A child graph that pauses to ask a question fails its parent** when it was started with the fan-out call.
    Report 03, finding 1.
12. **The thread pool's "stuck worker" count only goes up.** After enough slow nodes over the life of a process, the
    pool refuses all work until restart. Report 03, finding 2. `gems/tamoz-concurrency/lib/tamoz/pool/threads.rb:45-52`.
    Re-checked.
13. **A node that raises a non-standard Ruby error leaves no failure record and cancels the caller's shared stop
    token.** Report 03, finding 3.

### High — safety and data

14. **The "never read credential files" rule is skipped by the search and glob tools.** With the default path they
    give the policy no target to match, and the file walk does not skip dot files. Report 04, finding 1.
    `gems/tamoz-agent-kernel/lib/tamoz/agent/request_projection.rb:25-30`. Re-checked.
15. **The approval path check looks in the process folder, not the workspace.** A symlink or a different letter case
    gets past a deny rule when the process was started elsewhere. Report 04, finding 2.
    `gems/tamoz-approval/lib/tamoz/approval/target_path.rb:12-15`. Re-checked.
16. **A recovered "it did complete" verdict stores no result,** so a later replay returns an empty value. Report 01,
    finding 1.
17. **Reconciling an effect does not check which thread it belongs to.** A writer for one thread can close another
    thread's effect. Recording without a valid lease is by design; crossing threads is not. Report 01, finding 2.
    `gems/tamoz-sqlite/lib/tamoz/sqlite/effect_reconciler.rb:48-57` against `:195-198`. Re-checked.
18. **The rule "no effect gets more than three attempts" is enforced on one branch only.** A repeat-safe effect such
    as a model call gets a fourth, fifth and sixth attempt with no stop. Report 01, finding 6.
    `gems/tamoz-agent-kernel/lib/tamoz/agent/effect_dispatcher.rb:142` is the only check. Re-checked.
19. **A late "failed" receipt from an old owner settles an "unknown" unsafe effect with no reconciliation flag and a
    misleading audit mark.** The late settling itself is the tested design; the missing flag is the defect. Treat as
    medium. Report 01, finding 12; narrowed by report 14, claim G.
20. **A step whose results cannot be merged leaves the thread stored as "running".** Every continue runs the nodes
    again and fails the same way. Report 03, finding 12.
21. **A running worker never re-reads a profile.** After an edit, old threads keep the old copy, every child task
    fails, and new threads fail with a misleading message. Needs an owner decision on what an edit should mean.
    Report 02, finding 12.

### High — evidence that says more than it proves

22. **Two conversation-isolation metrics always pass.** The check returns 1 or 0, and Ruby treats 0 as true.
    Report 06, finding 1. `gems/tamoz-evals-runner/lib/tamoz/evals/benchmark/openclaw_comms_oracles_boundaries.rb:79-82`.
    Re-checked.
23. **The benchmark can never say "go",** because the strongest baseline is handed the threshold that defines the
    truth and scores 30 of 30. Report 06, finding 2.
24. **The "95% interval" is not a real bootstrap** and has zero width with one scenario family. Report 06, finding 3.
25. **The committed autonomy scorecard is four months old** and its safety-counter line is not checked by the script.
    Report 06, finding 5.

### High — gates and docs

26. **A change that touches only docs skips the pipeline, but seven gates read those docs,** including the pinned
    benchmark protocol and the decision-record checks. Report 07, finding 2 and report 09, finding 2.
    `.github/workflows/ci.yml` (`paths-ignore`). Re-checked.
27. **The architecture check passes silently when its tool is missing,** which is always the case on the pipeline.
    Report 07, finding 3. `Rakefile:461`. Re-checked.
28. **The guard for "second home" drift takes 0.14 seconds but sits in the slow lane.** Report 07, finding 4.
29. **`AGENTS.md` and the contributor guide describe the pipeline wrongly, in opposite directions.** `AGENTS.md` says
    the pipeline does not run the linter; `ci.yml` does run it. Report 09, finding 1. Re-checked.
30. **The changelog has no entry for the feature merged after the release tag.** Report 09, finding 3.
31. **The quickstart's first real-model command names a model the project's own catalog says is gone.** Report 09,
    finding 4.
32. **The self-improvement gem uses the profile gem without declaring or loading it.** Installed alone it crashes.
    Report 10, finding A1. Re-checked by reproduction.
33. **The stream worker's development port listens on every network interface with no login,** and the security
    policy, the limitations page and the security model do not say so. Only a decision record does. Report 05,
    finding 6 and report 09, finding 15. `gems/tamoz-stream/lib/tamoz/stream/worker_server.rb:80-84`. Re-checked.

### High — found by the second wave

34. **The same episode sent again one second later ends "failed", after its decision was already put on the stream.**
    The stored row includes the clock time of the run, so the second delivery looks like a different result.
    Report 11, finding 1. `gems/tamoz-stream/lib/tamoz/stream/situation_request.rb:633`.
35. **A tool server that crashes once is never started again** unless the tool is on the read-only list. After two
    more failed calls the circuit breaker opens, and nothing in the product ever closes it. Report 12, finding 1.
    `gems/tamoz-mcp/lib/tamoz/mcp/invocation/exchange.rb:45-51`. Re-checked: no code outside the tool-server gem calls
    the reset.
36. **Every graph step writes the whole state to disk again.** Measured: a six-node run writes 2.5 MB at 200 messages
    and 12.6 MB at 1,000 messages. Cost per step grows with the length of the conversation. Report 13, finding 1.
    `gems/tamoz-sqlite/lib/tamoz/sqlite/checkpoint_committer.rb:93`.

37. **One "slow down" or "briefly unavailable" answer from the model provider ends the whole turn.** The work loop
    sends each model request exactly once. Report 16, finding 1.
38. **A timeout, a dropped connection and even a refused connection all become "outcome unknown" and block the turn,**
    although the same code marks a model call as safe to send again. Report 16, finding 2.
39. **One file that is not valid text makes every text search in that folder fail.** A small picture or a compiled
    file is enough. Report 15, finding 1. `gems/tamoz-tools/lib/tamoz/tools/read_operations.rb:166-173`. Re-checked.
40. **The check time limit does not apply when the check leaves a background process behind.** The runner waits for
    the output pipes to close, so a process that never exits blocks for ever. Report 15, finding 2.
    `gems/tamoz-tools/lib/tamoz/tools/check_runner.rb:77-85`. Re-checked.

## What the independent re-check said

A fresh checker was told to disprove fourteen high findings (report 14). Result: ten hold, four hold in a
weaker form, none is wrong. Two have a part that was not checked.

| Finding | Verdict |
|---|---|
| Network blip stops every channel (item 4) | Holds |
| Refused reply recorded as "maybe sent" (item 5) | Holds, and it is never retried; "never reported" not checked |
| Long non-Latin message freezes the bot (item 3) | Weaker: only 3-byte scripts over about 2,730 characters |
| Paused child fails its parent in a fan-out (item 11) | Holds |
| Non-standard error cancels the shared stop token (item 13) | Holds, reproduced; "no failure record" not checked |
| Recovered "it did complete" stores no result (item 16) | Holds, reproduced |
| Late "failed" receipt (item 19) | Weaker: only the missing flag is a defect |
| Approval wait counted as work time (item 8) | Weaker: one of the two limits |
| Strongest baseline gets the answer key (item 23) | Holds |
| Interval is not a real bootstrap (item 24) | Holds |
| Options after the verb become task text (item 10) | Holds |
| Repair half of self-healing has no caller | Holds |
| Read-only tool always allowed (report 04, finding 3) | Weaker: an accepted risk in the decision record |
| Session write approval covers every file (report 04, finding 4) | Holds |

## Themes across the reports

**1. Failures are swallowed.** The most damaging findings share one shape: something fails and nothing is said. The
schedule stops, the bot freezes, tracing turns itself off, a failed memory write disappears, the lease renewal thread
dies, the architecture check is skipped. In most cases the fix is one log line or one raised error at a `rescue`.

**2. Built but not connected.** A large amount of tested code has no caller in the product:

- the "repair" half of self-healing, about 1,700 lines (report 08, finding 3);
- the candidate lifecycle of self-improvement, about 500 lines (report 08, finding 5; report 10, A2);
- the tracing export gem, 420 lines (report 08, finding 4);
- the approval answer path of the stream worker and the tool server's question-and-answer path (report 11,
  finding 7; report 12, finding 7);
- a crash-test rig of about 3,760 lines inside the evals-runner gem that only tests use (report 06, finding 9);
- about 50 more library methods called only from tests (report 10, A5).

Green tests on unconnected code make the product look more finished than it is. The owner rule already covers this:
connect it, or move it to a plan and delete it.

**3. The gates do not gate.** The pipeline runs a subset; docs-only changes skip it; the architecture check passes
when absent; the quality ratchets are in no gate; committed evidence is stale. The written description of the gates
is wrong in three places. Fixing report 07 findings 1 to 4 is a few lines of YAML and Rake and closes most of this.

**4. One failure is treated as final.** One provider hiccup ends a turn, one crash retires a tool server, one bad
file breaks search, one network error exits the process. Each needs a small, bounded retry or a skip, not new
machinery.

**5. Limits are measured at the wrong place or time.** Budgets after the turn. A count over the oldest 10,000 rows.
Approval waits counted as work. A byte limit against a character limit.

**6. Policy checks look at the wrong thing.** The path check resolves against the process folder. Search and glob
give no target. A read-only mark beats the default tier (the approval decision record lists this as an accepted
risk; report 14, claim M). A session grant is keyed on the absolute path, so it covers
every file. These are four small, separate fixes in report 04.

**7. Copies drift.** Five canonical-JSON writers with different rules, six deep-freeze helpers, eleven test files
with their own scripted model, three hand-kept gem maps.

## Suggested order of work

**Wave 1 — small fixes, each with a failing test first (items 1, 3, 4, 5, 9, 10, 12, 14, 15, 22, 33, 35, 37, 38, 39, 40).** All are marked
small effort. Each one is a bug a user or an attacker can hit today.

**Wave 2 — make the gates true (items 2, 26, 27, 28, 29).** Add a second pipeline job for the complete gate, narrow
the docs skip, fail when the architecture tool is missing on a developer machine, move the fast guard to the everyday
gate, and correct `AGENTS.md`.

**Wave 3 — budgets and durability (items 6, 7, 8, 16, 17, 18, 19, 20, 34, 36).** These touch the effect journal and the worker. Read the decision
records first, as `AGENTS.md` requires.

**Wave 4 — decide: connect or delete.** Self-healing repair, the candidate lifecycle, the tracing export gem, the
test-only crash rig. Each needs an owner decision, not code.

**Wave 5 — evidence.** Fix the eval statistics (items 23, 24), refresh the scorecard and the release pin (item 25),
then run one real-model evaluation.

## Decisions only the owner can make

- What should a profile edit do to a running worker (item 21)?
- Should a user's stop apply to all four routes or only the work route (report 02, finding 6)?
- Are the four unenforced profile budgets going to be enforced or removed (report 02, finding 9; report 08,
  finding 14)?
- Keep or delete the old tool-error class names that the core gem still writes (report 10, A8)?
- Connect or delete each block of unconnected code (Wave 4).
- Upgrade the architecture map tool: the installed server is v0.5.6 and v0.5.9 is available (report 10, A11).

## Corrections to what the project believes

- `AGENTS.md` says the pipeline runs neither the architecture tool nor the linter. It does run the linter.
- An earlier note said the model-call budget had an unfixed bug. That exact bug (work-route calls were not counted)
  is fixed on this branch. Three other budget problems remain (items 6, 7, 8).
- Fourteen of 54 accepted decision records are marked partly built (report 09, finding 11).

## What is good

- No dependency cycle between the 32 gems, and no constant defined by two gems (report 10).
- Effect keys are built from the request, never the answer. A finished receipt cannot be overwritten. Lease checks
  run inside the same transaction as the write they protect. All SQL uses bound parameters (report 01).
- File tools stay inside the workspace; no shell is used anywhere; no `eval`, no unsafe YAML or Marshal loading;
  unknown tools fail closed; the web client pins the address it checked (report 04).
- Out of 4,017 test methods, one lacks an assertion. There is no mocking library; tests use real stores and
  hand-written fakes. The suite checks its own lanes (report 07).
- Canonical JSON, hashing, the work-claim query and the database settings were measured and are fast enough
  (report 13).
- Gem versions are pinned to each other exactly, and packages ship only library code.
