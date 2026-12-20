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

**Owner decisions needed:** none for this batch.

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
| A1 | A writer for one thread cannot reconcile another thread's effect (report 01, finding 2) | test in the SQLite effect journal tests; mutation: drop the scope check | OPEN |
| A2 | A reconciled "completed" effect replays with its recorded result or stops; it never replays as success with an empty value (01 #1) | SQLite effect journal test | OPEN |
| A3 | A repeat-safe effect is not granted more than the decided number of attempts on the SQLite path (01 #6) | SQLite effect journal test | OPEN |
| A4 | The credential-file deny rule also holds for search and glob (04 #1) | approval or toolbox test with a `.env` in a temp workspace | OPEN |
| A5 | The approval path check resolves against the workspace, so a symlink or another letter case is still denied when the process folder differs (04 #2) | approval test run from another folder | OPEN |
| A6 | One session write approval does not cover every file in the workspace (04 #4) | approval test | OPEN |
| A7 | Verdicts still come only from the policy YAML; no verdict is hardcoded by these fixes | review | OPEN |

## B. Function — one row per package

Scripted or fixture providers in these tests prove plumbing only.

| # | Package (worktree branch) | Findings | Check | Status |
|---|---|---|---|---|
| B1 | Scheduler and channels (`audit-fix/p1`) | 05 #1 schedule stops after 50 runs; 05 #2 one oversize message blocks the batch; 05 #3 network errors are temporary; 05 #4 a refused reply is recorded as failed | new tests, each seen red first | OPEN |
| B2 | Graph and thread pool (`audit-fix/p2`) | 03 #2 stuck count; 03 #3 non-standard error; 03 #1 paused child in a fan-out; 03 #12 unmergeable step; 03 #5 join rescue | new tests, each seen red first | OPEN |
| B3 | Approval and file tools (`audit-fix/p3`) | 04 #1, #2, #4; 15 #1 non-text file breaks search; 15 #2 check time limit; 15 #3 list patch ambiguity; 15 #4 long line loop | new tests, each seen red first | OPEN |
| B4 | Session and command line (`audit-fix/p4`) | 08 #1 read-back is saved again; 08 #2 options after the verb and `ask --help`; 08 #11 `memory show` with no id; 08 #8 and #9 silent failures say something | new tests, each seen red first | OPEN |
| B5 | Model path (`audit-fix/p5`) | 16 #1 work loop retries; 16 #2 a refused connection is not "unknown"; 16 #3 retryable statuses | new tests, each seen red first; the episode path's bytes on the wire do not change | OPEN |
| B6 | Evals (`audit-fix/p6`) | 06 #1 zero treated as true; 06 #13 "PASS" with no task run; 06 #8 missing number turned into zero; 06 #12 fired safety gate ignored | new tests, each seen red first | OPEN |
| B7 | Effect journal (`audit-fix/p7`) | 01 #1, #2, #3, #6; 01 #7 model-call count not capped at the oldest 10,000 rows | rows A1 to A3 plus new tests | OPEN |
| B8 | Packaging, docs, pipeline (`audit-fix/p8`) | 10 A1 undeclared gem dependency; 09 #1 wrong pipeline description in `AGENTS.md` and the contributor guide; 09 #4 retired model in the quickstart; 07 #2 docs-only skip narrowed; command-line reference and help list the missing verbs | packaging and documentation tests | OPEN |
| B9 | Tool servers (`audit-fix/p9`) | 12 #1 a crashed server is started again for the next call; 12 #2 output size limit; 12 #5 dead server is not an "argument error"; 10 A3 colliding keys are refused | new tests, each seen red first | OPEN |

## D. Gates

| # | Gate | Status |
|---|---|---|
| D1 | `bundle exec rake ci` on the merged branch: no red that was green at the baseline | OPEN |
| D2 | `rake ci_full` under `LANG=C` and under `en_US.UTF-8`: no red that was green at the baseline | OPEN |
| D3 | `bundle exec rubocop` on changed files: no new offense | OPEN |
| D4 | Architecture map: `diff_snapshot` shows no new cycle or unintended coupling | OPEN |
| D5 | One live conveyor story (`s1-a`, row 1) passes after the merge, as it did before (real model: this is the only row that is behavior evidence) | OPEN |

## E. Simplicity and standards

| # | Row | Status |
|---|---|---|
| E1 | No new class, mechanism or setting unless a row above cannot pass without it | OPEN |
| E2 | No comments added except a one-line "why" for a safety rule | OPEN |
| E3 | No backward-compatibility code, no handling of cases that cannot happen | OPEN |
| E4 | Tests added to existing test files where one fits | OPEN |

## F. Honesty and records

| # | Row | Status |
|---|---|---|
| F1 | A finding that turned out wrong or weaker is said so here and in the hand-back, not fixed anyway | OPEN |
| F3 | A fix that alters a decided rule updates its decision record in the same change, or is dropped | OPEN |

## Review log

Three fresh reviewers per package, each with its own lens: (1) is the fix correct and complete on the paths people
use; (2) does each new test fail without its fix, and does it test the real seam; (3) owner rules, simplicity and
scope. One entry per package: findings by severity, what was fixed, what was noted.

## Loop log

(baseline results, then one line per iteration)
