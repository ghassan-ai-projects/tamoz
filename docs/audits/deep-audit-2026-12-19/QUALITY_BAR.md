# Deep audit fixes, batch one — quality bar

**Task:** fix the small, confirmed findings of the 2026-12-19 deep audit · **Owner:** Ghassan · **Size:** L ·
**Set:** 2026-12-20 (before the change)
**Plan:** [README.md](README.md), "Fix these first" and "Suggested order of work" ·
**Governing rules:** the effect journal decision (ADR-016), no backward compatibility (ADR-059), gem boundaries
(ADR-052), approval policy is data (ADR-053), a received channel file is never stored (ADR-064), the invariants ·
**Branch:** `audit-2026-12-19-fixes`, cut from `origin/main` at `f9e67b6c`

Status values: `PASS` (evidence named) · `FAIL` · `OPEN` · `BLOCKED` · `WAIVED` (owner only).

## 0. Outcome and fence

**Outcome:** each finding listed in section B has a test that failed before its fix and passes after it, the
everyday gate and the complete gate are no redder than at `f9e67b6c`, and one live conveyor story still runs end to
end through the simulator, the stream service, the Tamoz stream worker and a real model.

**Done when:** every row is PASS or carries a named reason, each package was reviewed by three fresh agents (owner
policy, 2026-12-20) with no open critical or high finding, and the last loop iteration changed nothing.

**Not in scope (stays in the audit as open work):**

- Anything that needs an owner decision: what a profile edit does to a running worker, stops on all four routes,
  unenforced budgets, connect-or-delete for self-healing repair, the candidate lifecycle and the tracing export gem.
- Budgets checked before the turn (report 02, finding 1) and approval wait time (finding 3): medium work on the
  worker, next batch.
- A second pipeline job for the slow tests: it cannot be proven without pushing; proposed, not built.
- The stream worker's development port binding: left as is so the stream flow is not disturbed.
- Eval statistics redesign (report 06, findings 2 and 3), plan sprawl, comment cleanup, large-file splits.
- Rare cases. Where a fix has an unusual corner, the corner is noted here, not built.

**Owner decisions needed:** ten, listed in [FUTURE_PLAN.md](FUTURE_PLAN.md) section 1. None blocks what was merged.

## 1. Seam

| # | Question | Answer |
|---|---|---|
| 1.1 | Which seams are extended? | Each fix changes an existing method named in its report section. No new class is expected. |
| 1.2 | What already does part of this? | Each implementer names it in its hand-back before writing code. |
| 1.3 | Blast radius | Each package stays inside the gems listed for it. A cross-gem interface change stops the package and goes to the owner. |
| 1.4 | Baseline | `rake ci` and one live conveyor story (`s1-a`, row 1) run at `f9e67b6c` before any change. The story runs the stream service at its `origin/main` (`9be784c9`) and the simulator at its HEAD (`88b99b23`), which both speak plant wire contract 1.6.0; the local stream checkout is 119 commits behind and speaks 1.5.0. Results in the loop log. |

## A. Safety and authority

| # | Property | Check | Status |
|---|---|---|---|
| A1 | A writer for one thread cannot reconcile another thread's effect (report 01, finding 2) | test in the SQLite effect journal tests; mutation: drop the scope check | PASS: `test_reconciliation_refuses_a_foreign_writer_row_scope_but_not_a_lost_lease`; dropping either half of the check turns it red |
| A2 | A reconciled "completed" effect replays with its recorded result or stops; it never replays as success with an empty value (01 #1) | SQLite effect journal test | OPEN: not built, needs a kernel change ([FUTURE_PLAN.md](FUTURE_PLAN.md) 1.3) |
| A3 | A repeat-safe effect is not granted more than the decided number of attempts on the SQLite path (01 #6) | SQLite effect journal test | OPEN: not built, needs a shared constant in the core gem (FUTURE_PLAN 1.4) |
| A4 | The credential-file deny rule also holds for search and glob (04 #1) | approval or toolbox test with a `.env` in a temp workspace | OPEN: not built, needs a cross-gem toolbox option (FUTURE_PLAN 1.2) |
| A5 | The approval path check resolves against the workspace, so a symlink or another letter case is still denied when the process folder differs (04 #2) | approval test run from another folder | PASS: `test_a_target_names_the_same_file_for_the_deny_rule_as_for_the_toolbox`; about 70 spellings probed, none moved from deny or ask to allow |
| A6 | One session write approval does not cover every file in the workspace (04 #4) | approval test | PASS: a session write grant covers one top-level folder (`test/approval_grant_key_test.rb`) |
| A7 | Verdicts still come only from the policy YAML; no verdict is hardcoded by these fixes | review | PASS: no file under `gems/tamoz-approval/policy/` changed; reviewers found no verdict in Ruby |

## B. Function — one row per package

Scripted or fixture providers in these tests prove plumbing only.

| # | Package (worktree branch) | Findings | Check | Status |
|---|---|---|---|---|
| B1 | Scheduler and channels (`audit-fix/p1`) | 05 #1 schedule stops after 50 runs; 05 #2 one oversize message blocks the batch; 05 #3 network errors are temporary; 05 #4 a refused reply is recorded as failed | new tests, each seen red first | PASS for 05 #1, #2, #3. 05 #4 not built (FUTURE_PLAN 1.5) |
| B2 | Graph and thread pool (`audit-fix/p2`) | 03 #2 stuck count; 03 #3 non-standard error; 03 #1 paused child in a fan-out; 03 #12 unmergeable step; 03 #5 join rescue | new tests, each seen red first | PASS for 03 #2 and #1. 03 #3 dropped, 03 #12 held, 03 #5 found weaker and left (FUTURE_PLAN 1.7, 2, 3) |
| B3 | Approval and file tools (`audit-fix/p3`) | 04 #1, #2, #4; 15 #1 non-text file breaks search; 15 #2 check time limit; 15 #3 list patch ambiguity; 15 #4 long line loop | new tests, each seen red first | PASS for 04 #2, #4 and 15 #1 to #4. 04 #1 not built (row A4) |
| B4 | Session and command line (`audit-fix/p4`) | 08 #1 read-back is saved again; 08 #2 options after the verb and `ask --help`; 08 #11 `memory show` with no id; 08 #8 and #9 silent failures say something | new tests, each seen red first | PASS: all five, plus help after every task verb and corrected docs |
| B5 | Model path (`audit-fix/p5`) | 16 #1 work loop retries; 16 #2 a refused connection is not "unknown"; 16 #3 retryable statuses | new tests, each seen red first; the episode path's bytes on the wire do not change | PASS for 16 #2. 16 #1 held for the owner, 16 #3 dropped (FUTURE_PLAN 1.1, 2) |
| B6 | Evals (`audit-fix/p6`) | 06 #1 zero treated as true; 06 #13 "PASS" with no task run; 06 #8 missing number turned into zero; 06 #12 fired safety gate ignored | new tests, each seen red first | PASS: all four, plus "every trial timed out" no longer passes |
| B7 | Effect journal (`audit-fix/p7`) | 01 #1, #2, #3, #6; 01 #7 model-call count not capped at the oldest 10,000 rows | rows A1 to A3 plus new tests | PASS for 01 #2, #3, #7 (#7 partly: FUTURE_PLAN 3). 01 #1 and #6 not built (rows A2, A3) |
| B8 | Packaging, docs, pipeline (`audit-fix/p8`) | 10 A1 undeclared gem dependency; 09 #1 wrong pipeline description in `AGENTS.md` and the contributor guide; 09 #4 retired model in the quickstart; 07 #2 docs-only skip narrowed; command-line reference and help list the missing verbs | packaging and documentation tests | PASS for 09 #1, 09 #4 and the gem maps. 10 A1 reverted (FUTURE_PLAN 1.6). The docs-only skip (07 #2) was not touched |
| B9 | Tool servers (`audit-fix/p9`) | 12 #1 a crashed server is started again for the next call; 12 #2 output size limit; 12 #5 dead server is not an "argument error"; 10 A3 colliding keys are refused | new tests, each seen red first | PASS for 12 #2 and 10 A3. 12 #1 and #5 not built: a written plan decides today's behaviour (FUTURE_PLAN 1.8) |

## D. Gates

| # | Gate | Status |
|---|---|---|
| D1 | `bundle exec rake ci` on the merged branch: no red that was green at the baseline | PASS: `rake ci` exit 0 on a quiet machine, 389 test files all passed, 45.6 s. The pull request pipeline passed too |
| D2 | `rake ci_full` under `LANG=C` and under `en_US.UTF-8`: no red that was green at the baseline | PASS: UTF-8 3,588 runs, 0 failures, 0 errors. `LANG=C` 18 errors, the same 18 on unchanged main. Slow lane, each of 45 files run by name: 44 green, one red in both locales and on unchanged main |
| D3 | `bundle exec rubocop` on changed files: no new offense | PASS: 1,469 files inspected, no offenses |
| D4 | Architecture map: `diff_snapshot` shows no new cycle or unintended coupling | PASS: `rake quality:architecture` exit 0 with the baseline pinned at `f9e67b6c`; no new cycle or layer finding |
| D5 | One live conveyor story (`s1-a`, row 1) passes after the merge, as it did before (real model: this is the only row that is behavior evidence) | PASS (2026-12-21, real model `glm-5.3-flash`, branch head `439bc4b8`): the Go test passed in 920 s; 4 episodes, 4 model calls, 9,375 tokens in and 7,642 out; no refused request; 4 plant commands succeeded; outcome valid, beats `do_nothing` and policies b1 to b4. One run, on the branch only: the owner asked for a proof that it works, so unchanged main was not run with the real model |

## E. Simplicity and standards

| # | Row | Status |
|---|---|---|
| E1 | No new class, mechanism or setting unless a row above cannot pass without it | PASS: no new class or setting. One new required field, `workspace_root` on `Approval::Request` (FUTURE_PLAN 1.10); one six-item list, `TASK_HANDLERS` |
| E2 | No comments added except a one-line "why" for a safety rule | PASS: reviewers found no added comment; one test comment was replaced by a named constant |
| E3 | No backward-compatibility code, no handling of cases that cannot happen | PASS |
| E4 | Tests added to existing test files where one fits | PASS: every new test sits in an existing test file |

## F. Honesty and records

| # | Row | Status |
|---|---|---|
| F1 | A finding that turned out wrong or weaker is said so here and in the hand-back, not fixed anyway | PASS: weaker or wrong findings are named in FUTURE_PLAN sections 1 to 3 and in rows B1 to B9 |
| F3 | A fix that alters a decided rule updates its decision record in the same change, or is dropped | PASS: no decided rule was altered. Fixes that would alter one were held or dropped (work loop retry, breaker reset, unmergeable step) |

## Review log

Three fresh reviewers per package, each with its own lens: (1) is the fix correct and complete on the paths people
use; (2) does each new test fail without its fix, and does it test the real seam; (3) owner rules, simplicity and
scope. One entry per package: findings by severity, what was fixed, what was noted.

No reviewer raised a critical finding on any package. "Round two" means three fresh reviewers on the follow-up commits.

| Package | Verdicts | Fixed after review | Noted, not built |
|---|---|---|---|
| Scheduler and channels | merge ×3 | wording in a test, the Telegram README and one header | outage replies marked "unknown"; gateway start not retried |
| Model path | one high: the first commit goes against the model boundary decision (ADR-048) | only the "refused connection is not unknown" commit was merged; a connection-reset test was added | work loop retry held; server-error retry list dropped |
| Graph and pool | one high: catching script errors makes the live worker drop them silently | that commit was dropped; a rule line and a design clause were added | two paused children on the single-child path |
| Packaging and docs | merge after one revert | the gem dependency commit was reverted: it broke the pinned benchmark protocol digest | a fourth stale gem map |
| Approval and file tools | round one: one high (two spellings got past the credential rule). Round two: merge ×3 | the two spellings; a third rare one (the `://` exemption was removed); single-file search keeps its error; no workspace root means no session grant | search and glob still skip the rule |
| Session and command line | round one: the option rule refused ordinary task words. Round two: merge ×3 | rule narrowed to the command line's own options; help first after every task verb; three untrue doc lines; clearer refusal text | a task that names one of Tamoz's own options unquoted is refused, by design |
| Evals | merge ×2, fix first ×1 | "every trial timed out" fails; a passing-side test; one sentence in the study document | a fired-gate run still becomes the next comparison point |
| Effect journal | merge ×3 | a receipt test that also changes the error | the effect count is still global, and slower on a very large database |
| Tool servers | merge ×2, fix first ×1 | the limit test now cuts inside a non-ASCII character and checks the text left; two distinct keys are accepted | colliding keys in an input request end the step |

## Loop log

All gate runs were made in clean detached copies: unchanged main (`f9e67b6c`) and the merged branch.

**Baseline, unchanged main**
- `rake ci` (UTF-8): every test passes; exit 1 only for two test files over their 6.5 s limit at load 37.
- Live conveyor story (`s1-a`, row 1): the simulator, the stream service and the Tamoz worker ran and exchanged three
  episodes; each ended at the model call with `http_failure 401`. **The 401 was my fault, not the key's:** the script
  that read `ZAI_API_KEY` from `.env` removed characters from it. Read correctly, the key works on the coding-plan
  endpoint (HTTP 200). So this run is plumbing only, and no real-model baseline exists yet.

**Iteration 1, merged branch**
- `rake ci`: two failing tests. `test_every_canonicality_comparison_site_is_accounted_for` failed because the receipt
  fix added two byte comparisons: its map was updated (`c74f47f6`). `test_two_processes_racing_for_one_namespace_have_one_live_fence`
  failed 2 of 3 times at load near 100, then passed 4 of 4 on both copies; the fixes do not touch lease code.
- Lint: one long line, fixed by a small-model agent (`254f0059`). An autocorrect of mine had restyled two files in
  `agenteval/`, which lint excludes; undone (`bbc516dc`).

**Iteration 2, merged branch**
- `rake test` (UTF-8): 3,588 runs, 35,033 assertions, 0 failures, 0 errors, 4 skips.
- `rake test` (`LANG=C`): 19 errors. 18 are in the talk eval tests and one authority test, identical on unchanged
  main. The 19th (`AttachmentTextTest`, a deadline test) passed twice when run alone.
- `rake test_slow`: stops at `test_harness_loads_context_engine_and_core_only`, red on unchanged main. The eight
  files after it were run by name in both locales: all pass, the four stream worker files included.
- `rake stream:proto:check`: exit 0. `rake quality:architecture`: exit 0.
- `bundle exec rubocop`: no offenses.
- Live conveyor story (`s1-a`, row 1) on the merged branch: same as the baseline, with the same damaged key. Three
  episodes, each ended at the model call with `http_failure 401`, zero model calls. Plumbing only.

**Iteration 3:** nothing changed in the code. Rows A2, A3 and A4 stay OPEN by decision (owner items).

**Iteration 4, pushed branch (`113c009c`), machine quiet (load 7 to 12)**
- `rake ci`: exit 0. 389 test files across 9 workers, all passed, no file over its time limit, 45.6 s. The
  architecture check needs a baseline pinned in the copy it runs in; pinned at `f9e67b6c`.
- Pull request pipeline (GitHub, job `test`): passed in 1 m 46 s.
- `rake test`, UTF-8: 3,588 runs, 35,033 assertions, 0 failures, 0 errors, 4 skips.
- `rake test`, `LANG=C`: 18 errors (6 `TalkChecksTest`, 9 `TalkEvalControlsTest`, 2 `TalkFixturesTest`, 1
  `RulePromotionAuthorityTest`). The same four files give the same 18 errors on unchanged main. The 19th error of
  iteration 2 did not come back.
- Slow lane, all 45 files run one by one in both locales: 44 green, 549 runs. The one red file is
  `test/dependency_isolation_test.rb` (`test_harness_loads_context_engine_and_core_only`), red in both locales on
  unchanged main too.
- Real executable: `--help` after each of the six task verbs exits 0 with the help text; `ask fix it --json`,
  `ask fix it --model=x` and `ask what does ruby --version print` exit 64 with the hint.
- Live conveyor story with the real model (2026-12-21): passed on the branch, 4 model calls. See row D5.
