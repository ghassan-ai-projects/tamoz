# Tests and gates — deep audit, 2026-12-19

Scope: the test suite, the rake gates, the continuous-integration workflow, the linter setup, the quality
ratchets and the written testing rules. Branch `studio-runtime-requests`, head `3480d039`.

No file in the repository was changed except this report. Six single test files were run, one at a time.
The full suite, `rake ci` and `rake ci_full` were not run.

## What I read (files and how much of each)

| File | How much |
|---|---|
| `.github/workflows/ci.yml` (39 lines) | all |
| `Rakefile` (881 lines) | lines 1–310 and 374–583 in full; the rest by task name only |
| `test/support/test_suite.rb` | all (lane and identity logic) |
| `test/test_helper.rb` | first 60 lines |
| `.rubocop.yml` (58 lines) | all |
| `.rubocop_todo.yml` (5,278 lines) | header, then counted by script; not read line by line |
| `.agent/rules/testing.md` (141 lines) | all |
| `AGENTS.md` | all |
| `script/coverage_hook.rb`, `script/check_baseline_drift` | all |
| `script/regenerate_quality_baseline` (318 lines) | not read; only its output file `docs/code-quality-baseline.json` |
| `docs/code-quality-baseline.json` | metadata, coverage, rubocop and reek totals |
| `coverage/` | file dates and `.last_run.json`; the 87 MB result set was not parsed |
| `docs/audits/test-suite-audit-2026-08-24/OUTCOME.md` | first 70 lines |
| `docs/QUALITY_PROGRAM_STATE.md` | phase table only (lines 150–160) |
| `docs/QUALITY_PROGRAM.md`, `documentation/governance/testing-standard.md`, `docs/test-quality/*` | grep only |
| `test/` (543 Ruby files, 108,455 lines) | scanned by script and grep; about 15 files opened at the cited lines |
| `test/memory_boundary_test.rb`, `test/test_source_audit_test.rb` | all |
| `test/requirements_manifest_test.rb` | first 40 lines and the test list |

Measured facts used below (commands are given with each finding):

- 436 test files in all lanes; 389 in the everyday lane, 34 in the slow lane, 11 in the serial lane, 1 milestone, 1 real-model.
- 4,017 test methods (found with a Prism parse of every `*_test.rb`).
- 32 gems; only two (`tamoz-evals`, `tamoz-talk`) have a `test/` folder inside the gem. Everything else is tested from the top-level `test/`.

## Summary table

| # | Title | Severity | Confidence | Effort |
|---|---|---|---|---|
| 1 | The pipeline never runs the 45 slow and serial test files (crash matrix, SQLite oracle, packaging, MCP, worker, CLI) | Critical | confirmed by reading | M |
| 2 | A docs-only change skips the pipeline, but seven gates read those docs, including pinned benchmark JSON | High | confirmed by reading | S |
| 3 | The architecture check passes silently when its tool is missing, which is always the case on the pipeline | High | confirmed by reading | S |
| 4 | The guard for "second home" drift takes 0.14 s but sits in the serial lane, so the everyday gate never runs it | High | confirmed by reproduction | S |
| 5 | The quality ratchets (smells, coverage, baseline drift, linter-todo growth) are in no gate, and their baseline describes a 13-gem repository | Medium | confirmed by reading | S (delete) or M (revive) |
| 6 | No current coverage number exists; the last local run is from 4 October | Medium | confirmed by reading | M |
| 7 | The linter todo file silences 4,021 whole files across 219 rules; new code in those files is never checked | Medium | confirmed by reading | M |
| 8 | Skipped tests and "pending gap" warnings are invisible in a green gate; one skip is live today | Medium | confirmed by reproduction | S |
| 9 | The written description of the gates is wrong in three places | Medium | confirmed by reading | S |
| 10 | Leak tests guard seven gems' internals; none guards the SQLite tables, and 16 SQL statements outside the SQLite gem name them | Medium | confirmed by reading (the grep); suspected (that each is a real breach) | S |
| 11 | 30 real `sleep` calls in the everyday lane against the "never sleep" rule; four are wall-clock expiry waits | Low | confirmed by reading | M |
| 12 | Half-finished move to the shared scripted model: 11 test files still carry their own copy | Low | confirmed by reading | S |

## Findings

### 1. The pipeline never runs the 45 slow and serial test files

**What is wrong.** The pipeline runs two commands: the linter and `rake ci`. `rake ci` runs only the everyday
lane. The 34 slow files and the 11 serial files run only in `rake ci_full`, and nothing in the pipeline calls
`rake ci_full` or `rake test_slow`. So the tests that guard durability, crash recovery, packaging and the
tool-server (MCP) path are checked only when a person remembers to run them on their own machine.

**Evidence.**

- `.github/workflows/ci.yml:38-39`:
  ```yaml
        - run: bundle exec rubocop
        - run: bundle exec rake ci
  ```
  It is the only workflow file (`ls .github/workflows/` shows `ci.yml` alone).
- `Rakefile:546-547`: `task ci: [:ci_budget_start, 'design:validate', 'adr:validate', 'adr:verify', :syntax, :test_fast, 'stream:proto:check', 'quality:architecture']`
- `Rakefile:224-226`: `task :test_fast do Rake::Task[:test_parallel].invoke(:skip_slow) end`
- `Rakefile:233-236`: with `skip_slow`, `parallel = TEST_LANES.fetch(:fast)` and `serial = []`.
- `Rakefile:552`: the gate says so itself: `ci: #{skipped} slow files were NOT run`.
- The release rehearsal does not run them either. `script/release_rehearsal:20` calls its step
  "full gate        `rake ci` under BOTH `LC_ALL=C` and `LC_ALL=en_US.UTF-8`", and line 157 runs
  `[RbConfig.ruby, "-S", "bundle", "exec", "rake", "ci"]`. So a release can be rehearsed and cut without the slow
  lane having run anywhere but on one person's machine. **Still open since the functionality audit of 2026-09-15**
  (`docs/audits/functionality-audit-2026-09-15/FINDINGS.md:137`: "`script/release_rehearsal:157` runs `ci` not `ci_full`").
- Counts (script over the `SLOW_TESTS` and `SERIAL_TESTS` lists in `Rakefile:49-109`): 34 + 11 = 45 files,
  15,131 lines, 535 test methods, about 618 seconds of recorded local run time (`TEST_WEIGHTS`, `Rakefile:171-217`).
  The everyday lane holds 389 files and 3,522 test methods. So about 13% of all test cases never run on the pipeline.
- What is in the 45: `agent_session_kill_matrix_test` (kills a child at each durable seam), `subagent_kill_test`,
  `research_durability_test`, `sqlite_raw_oracle_test`, `sqlite_convergence_probe_test`,
  `sqlite_scenario_driver_test`, `packaging_test` (builds every gem), `dependency_isolation_test` (28 cases that
  each gem loads only what it declares), `mcp_invocation_test`, `mcp_supervisor_test`, `agent_mcp_adversarial_test`,
  `agent_worker_test`, `agent_cli_test`, `agent_session_operations_test`, `work_loop_test`,
  `stream_worker_server_test`, `stream_episode_end_to_end_test`, `requirements_manifest_test`.

**Why it matters.** This has already let defects through. The project's own lesson file records two:

- `.agent/rules/testing.md:122-123`: "Telegram attachments' migration 24 shipped two commits before `ci_full` caught it."
- `.agent/rules/testing.md:128-129`: "PR #73 merged with six rows missing".

A concrete story: someone changes how an effect receipt is written. The everyday lane is green. The pipeline is
green. The change merges. The kill-matrix test, which is the only test that kills the process between "prepared"
and "started", would have failed, but nobody ran it. The owner rule that every external call goes through the
effect journal (ADR-016) is then guarded on `main` by a test that the pipeline does not run.

**Deep dive.** The split itself is sound. The slow files are slow for real reasons (child processes, gem builds,
a raw SQLite oracle), and the everyday gate has a 60-second budget (`Rakefile:526-528`). The gap is only that
the split was made for the developer loop and the pipeline inherited it. `CONTRIBUTING.md:40` says
"`rake ci_full` is the complete gate — nothing skipped. It is required for…" but nothing enforces it. The job
also has `timeout-minutes: 15` (`ci.yml:26`), which is too short for the slow lane on a hosted runner: 618 s
locally, and `.agent/rules/testing.md:16` says the runner is about twice as slow.

Some slow tests may not pass on a Linux runner as they are. `m2_evidence_test.rb:44-46` skips without an
operating-system sandbox, and the talk tests skip without Node. That is fine: they skip, they do not fail.
I did not check whether every slow file passes on Linux (see "Not checked").

**Recommended fix.** Add a second job to `.github/workflows/ci.yml` that runs `bundle exec rake test_slow`
with `timeout-minutes: 40`, on `push` to `main` and on pull requests. `test_slow` already runs the slow and
serial files one at a time (`Rakefile:146-150`), so no new rake code is needed. If 20-odd minutes per pull
request is too much, run that job only on `push` to `main` plus a nightly schedule; a red `main` the next
morning is still far better than never. Do not parallelise it: the serial list exists because those files
fight over shared paths (`Rakefile:86-93`), and `Rakefile:571-573` says why the deciding gate stays serial.
In the same change, make `script/release_rehearsal:157` run `ci_full`, which is what its own comment promises.

**How to prove the fix.** Open a throwaway pull request that breaks one slow test on purpose (for example
change an expected string in `test/packaging_test.rb`). The new job must go red. Revert, and it must go green.

---

### 2. A docs-only change skips the pipeline, but seven gates read those docs

**What is wrong.** The workflow ignores every change that touches only Markdown, `docs/**` or `documentation/**`,
both for pull requests and for pushes to `main`. But several gates exist only to check those files. A
docs-only pull request therefore merges with no check at all, and the breakage shows up on the next person's
unrelated code change.

**Evidence.**

- `.github/workflows/ci.yml:5-8` and `11-14`:
  ```yaml
      paths-ignore:
        - "**.md"
        - "docs/**"
        - "documentation/**"
  ```
- Gates that read the ignored paths, all part of `rake ci` (`Rakefile:546`): `design:validate`, `adr:validate`
  (numbering, links, catalog sync of `documentation/adr/`), `adr:verify` (every ADR's evidence still exists).
- The validator that `design:validate` runs is itself under the ignored tree: `Rakefile:330` is
  `ruby "docs/design-v0.1/validate_design.rb"`. A change to the validator alone runs no check.
- Tests that read the ignored paths (a search of `test/*_test.rb` for a path that starts with `docs/` or `documentation/` → 11 files).
  Eight of them are in the everyday lane: `documentation_test.rb`, `documentation_tree_test.rb`,
  `documentation_surface_test.rb`, `comms_adr049_consistency_test.rb`, `dependency_review_test.rb`,
  `openclaw_scenario_corpus_test.rb`, `openclaw_mission_controls_test.rb`, `openclaw_mission_runner_test.rb`.
  `agents_md_test.rb` reads `AGENTS.md`, which `**.md` also ignores.
- The ignored trees are not only prose. `git ls-files docs documentation | grep -v '\.md$' | wc -l` → 109 files,
  94 of them JSON. Among them: `documentation/benchmark/BENCHMARK_PROTOCOL.json` (the pinned wire digests and
  protocol hash), `documentation/adr/catalog.json`, `documentation/benchmark/holdout-pin/holdout-manifest.json`,
  `docs/requirements-manifest.json`, `docs/code-quality-baseline.json`.

**Why it matters.** `AGENTS.md` says the pinned digests and the protocol hash in `BENCHMARK_PROTOCOL.json`
"change only as a reviewed update". Today a pull request that edits only that JSON file runs zero checks. The
same holds for an ADR edit that breaks `adr:validate`, or a policy document whose wording a test pins
(`comms_adr049_consistency_test.rb`). The rule "Keep the record true" is enforced by `rake adr:validate adr:verify`,
and those are exactly the checks a record-only change skips. The failure then lands on the next code pull
request, whose author did not cause it. `.agent/rules/testing.md:46` already had to write a rule for that
situation ("A gate that is red before your change is not yours to chase").

**Deep dive.** The ignore list came from commit `b79afe6f` ("ci: skip the suite on docs-only changes"). The
intent was to save a run on prose edits. That was reasonable when docs were prose. Since then the repository
moved machine-checked records (ADR catalog, benchmark pins, requirement manifests) under the same two folders.

**Recommended fix.** In `.github/workflows/ci.yml`, delete both `paths-ignore` blocks. The everyday gate is
budgeted at about a minute of test time; that is cheap. If the owner wants to keep the saving for prose,
narrowing the list does not work either (ADRs are Markdown and they are machine-checked), so the simple and
correct choice is to remove the blocks.

**How to prove the fix.** A pull request that changes one character in `documentation/adr/catalog.json` must
start the workflow and fail at `adr:validate`.

---

### 3. The architecture check passes silently when its tool is missing

**What is wrong.** `rake ci` ends with the architecture check (enola: no dependency cycles, no layer
violations). If the enola program is not at `~/.local/bin/enola`, the task prints one warning line and
succeeds. The pipeline never installs enola, so there the check is always skipped and always green. The same
happens on any contributor machine without the tool.

**Evidence.**

- `Rakefile:457-463`:
  ```ruby
  task :architecture do
    if File.executable?(ENOLA_BIN)
      sh ENOLA_BIN, 'check', '--fail-on=cycles,layers', '--min-confidence=0.8', '.'
    else
      warn "architecture: skipped — no enola at #{ENOLA_BIN} (set ENOLA_BIN to run it)"
    end
  end
  ```
- `ci.yml` has no step that installs enola (whole file read; two `run:` lines only).
- `AGENTS.md:19` admits it: "CI runs neither enola nor RuboCop, so only your local run checks them."

**Still open since the functionality audit of 2026-09-15**
(`docs/audits/functionality-audit-2026-09-15/analyses/scripts-and-rake.md:416`: "A gate silently no-ops when a prerequisite is missing").

**Why it matters.** `AGENTS.md` calls gem boundaries "absolute" (ADR-052). On the pipeline, three things could
enforce them: enola (skipped), `dependency_isolation_test` (serial lane, not run: finding 1), and the regex
leak tests (seven gems only: finding 10). So a pull request that adds a cycle between two gems, written by
someone without enola, merges green. The warning line is also easy to miss: on success `rake ci` prints a
four-line summary about slow files right after it (`Rakefile:551-554`), and the skip is not mentioned there.

**Deep dive.** A check that can quietly not run is the same shape as a test that cannot fail. The repository
already knows this pattern and rejects it elsewhere: skips are worded "BLOCKED: node is not installed, so the
client modules were not tested" (`test/talk_client_js_test.rb:23`), and `AGENTS.md:108-109` says a
missing model or tool "is reported and never a pass".

**Recommended fix.** Two small steps, both in existing files:

1. `Rakefile:461`: when `ENV['CI']` is set, `abort` instead of `warn`. Then the pipeline cannot pretend.
2. `ci.yml`: add one step that installs the enola binary before `rake ci`. If enola cannot be installed on a
   hosted runner (I did not check how it is distributed), then drop `quality:architecture` from the pipeline
   run explicitly and say so in the `ci` summary lines at `Rakefile:551-554`, so the skip is printed next to
   the slow-file notice rather than scrolled away.

**How to prove the fix.** Run `ENOLA_BIN=/nonexistent CI=1 bundle exec rake quality:architecture`. Today it
exits 0. After the fix it must exit non-zero.

---

### 4. The "second home" guard takes 0.14 s but sits in the serial lane

**What is wrong.** Adding an accepted ADR, a command-line verb, a migration or a public API entry, or
renaming a test, also requires a row in `docs/requirements-manifest.json`. Only
`test/requirements_manifest_test.rb` notices a missing row. That file is in the serial list, so `rake ci` and
the pipeline skip it. But the file is not slow.

**Evidence.**

- `Rakefile:102`: `test/requirements_manifest_test.rb` is in `SERIAL_TESTS`.
- Reproduction: `ruby -Itest test/requirements_manifest_test.rb -v` → `11 runs, 3270 assertions, 0 failures`,
  wall clock 1.07 s including boot. The slowest case, `test_manifest_regenerates_from_the_authoritative_sources`,
  took 0.10 s; the other ten took 0.00–0.02 s each.
- It has no entry in `TEST_WEIGHTS` (`Rakefile:171-217`), so nobody measured it as slow.
- `.agent/rules/testing.md:125-129` records the cost: "Only `requirements_manifest_test` (serial, so
  `rake ci_full` only) notices. PR #73 merged with six rows missing".
- Only that one test file reads the manifest (`grep -rln "requirements-manifest\|requirements_manifest" test`
  → `test/requirements_manifest_test.rb` alone), so no other shard can race with it.

**Why it matters.** This is the cheapest high-value move in the report. The exact failure it prevents has
happened (pull request 73). The guard exists, is green, costs a seventh of a second, and is simply parked in
the wrong lane.

**Deep dive.** The serial list is for files that "build gems into shared paths, regenerate committed
artifacts, or spawn their own test subprocesses" (`Rakefile:86-89`). The manifest test does spawn
`script/generate_requirements_manifest`, and that script rewrites the manifest file with identical content
when nothing drifted (`script/generate_requirements_manifest:1164-1171`). That is probably why it was put in
the serial list. But no other test reads that file, so there is nothing for it to collide with.

The second "second home", the SQLite oracle (`script/tamoz_sqlite_oracle:15-17` pins `SCHEMA_VERSION = 28` and
a checksum by hand, "not read from the migrator"), has the same shape. Today only the two slow oracle tests
notice a mismatch. A three-line everyday test could compare the two pins:
`Tamoz::SQLite::Migrator::CURRENT_VERSION` (`gems/tamoz-sqlite/lib/tamoz/sqlite/migrator.rb:13`) and
`SCHEMA_CHECKSUM` (`migrator.rb:28`) against the two literals in the oracle script, read as text.

**Recommended fix.**

1. `Rakefile:102`: remove `test/requirements_manifest_test.rb` from `SERIAL_TESTS`. It then joins the everyday lane.
2. Add one case to an existing everyday SQLite test (for example `test/sqlite_kernel_test.rb`) that reads
   `script/tamoz_sqlite_oracle` as text and asserts its `SCHEMA_VERSION` and `SCHEMA_CHECKSUM` literals equal
   the migrator's constants.
3. Then shorten `.agent/rules/testing.md:119-132`: the two lessons become "the everyday gate catches it".

**How to prove the fix.** Delete one row from `docs/requirements-manifest.json` in a scratch worktree and run
`rake ci`: it must go red. Change `SCHEMA_VERSION = 28` to 29 in the oracle script: the new case must fail.

---

### 5. The quality ratchets are in no gate, and their baseline is months stale

**What is wrong.** The repository has four "ratchet" tasks: no new code smells (Reek), no coverage decrease,
no drift between the committed baseline and reality, and no growth of the linter todo file. None of them is a
prerequisite of `rake ci` or `rake ci_full`, and the pipeline runs none. Their shared baseline file describes
a repository that no longer exists.

**Evidence.**

- `Rakefile:514-515`: `desc 'The full quality gate: architecture'` / `task quality: ['quality:architecture']`.
  The aggregate "quality" task contains only the architecture check.
- `Rakefile:546` and `575`: neither `ci` nor `ci_full` lists `quality:reek`, `quality:coverage`,
  `quality:baseline_drift` or `quality:rubocop`.
- `docs/code-quality-baseline.json`: `"git": {"commit": "41579c7", "dirty": true}`; `"loc"` lists 13 gems and
  56,735 code lines; `"rubocop": {"total": 40169}`; `"coverage": {"line_total": 24291, ..., "tests": {"runs": 1397}}`.
  Today there are 32 gems, about 100,000 library lines and 4,017 test methods. Last commit to the file:
  `188bd125`, 2026-10-01.
- `docs/QUALITY_PROGRAM_STATE.md:156` still says: "ci includes the fast ratchets (rubocop gate, reek drift, enola)".
- Earlier reports of the same thing: `docs/repo-quality-audit-2026-08-20/dead-code.md:126`
  ("`script/check_baseline_drift` exits 1") and `docs/skills-review-2026-09-30/STATUS.md:117`
  ("`rake quality:reek` reports hundreds of files over baseline, and `quality:baseline_drift` fails. Neither is part of `rake ci`.").
  **Still open since the repository quality audit of 2026-08-20**, and upheld again as a major finding by the
  functionality audit of 2026-09-15 (`docs/audits/functionality-audit-2026-09-15/FINDINGS.md:136`: "`ci` omits the quality gates").

**Why it matters.** A ratchet that nobody runs gives no protection, but it still costs: 318 lines in
`script/regenerate_quality_baseline`, 46 in `script/check_baseline_drift`, about 80 lines of rake tasks, two
generated documents, and a paragraph in `CONTRIBUTING.md:65` telling contributors the ratchets exist. A new
contributor who runs `rake quality:reek` gets hundreds of failures that are not theirs.
`.agent/rules/testing.md:46-52` had to add a lesson just to tell agents not to chase them.

**Deep dive.** The ratchets were wired into `ci` on 2026-08-06 (commit `d499f537`, "Q1: ratcheting quality gates").
Five days later, on 2026-08-11, commit `769da8ea` removed them from both `ci` and the `quality` aggregate. That
commit is titled "Implement latency routing qualification and truthful feedback", so the removal is not named
anywhere in the history:

```
-task quality: ['quality:rubocop', 'quality:reek', 'quality:coverage', 'quality:architecture', 'quality:baseline_drift']
+task quality: ['quality:architecture']
```

So the ratchets enforced anything for five days out of the last four months. The machinery stayed. The owner rule is "simple
over complicated": either a gate runs, or it should not be in the tree.

**Recommended fix.** The simplest honest option: delete `quality:reek`, `quality:coverage`,
`quality:baseline_drift`, `script/check_baseline_drift`, `script/regenerate_quality_baseline`,
`docs/code-quality-baseline.json` and `docs/CODE_QUALITY.md`, and fix `CONTRIBUTING.md:65`,
`documentation/governance/quality.md:38` and `docs/QUALITY_PROGRAM_STATE.md:156` to say what is actually
enforced (linter at zero offenses, architecture check, test lanes). Keep `quality:rubocop_gate`. If the owner
wants coverage back, see finding 6: that is one number and one task, not this machinery.

**How to prove the fix.** `grep -rn "quality:reek\|baseline_drift\|code-quality-baseline" --include='*.md' --include=Rakefile .`
returns nothing outside dated audit folders, and `rake -T quality` lists only tasks a gate runs.

---

### 6. No current coverage number exists

**What is wrong.** Nobody can say today how much of the library the tests execute. The only numbers are old.

**Evidence.**

- `ls -la coverage/`: `.resultset.json` (87 MB) and `index.html` (32 MB), both dated 4 October. The folder is
  git-ignored (`.gitignore:5`), so this is one developer's local leftover.
- `coverage/.last_run.json`: `"line": 65.78, "branch": 35.29`. This is far below the committed baseline, so it
  is most likely a partial run (one lane), not the suite.
- Committed baseline (`docs/code-quality-baseline.json`): 89.45% lines, 69.22% branches, over 24,291 lines at
  commit `41579c7`. The tree has roughly doubled since.
- `docs/QUALITY_PROGRAM_STATE.md:160`: "Q5 Coverage quality | pending | ≥90/80 overall, ≥95/90 critical paths".
- `quality:coverage` (`Rakefile:433-454`) needs a full serial `rake test test_slow` run under coverage and is
  in no gate.

**Why it matters.** With 108,000 lines of tests it is tempting to assume coverage is high. The last trusted
branch number was 69%, which means about three branches in ten were never taken, and that was before 19 more
gems were split out. Error paths (lease lost, store unavailable, authority lookup fails closed) are exactly
the branches the owner rules care about, and exactly the ones that tend to be untested.

**Deep dive.** Coverage is collected only when `RUN_COVERAGE=1` (`test/test_helper.rb:3`). The slow lane spawns
child processes, and `script/coverage_hook.rb` exists to collect from them, but it writes per-test dump files
for a separate audit generator, not into the same result set. So even a fresh run undercounts code reached
only through child processes (the command-line tool, the worker).

**Recommended fix.** Do not rebuild a ratchet first. Get one honest number: run
`RUN_COVERAGE=1 SEED=1 bundle exec rake test test_slow` once on a quiet machine, then print line and branch
percent per gem from `coverage/.resultset.json` with `script/quality/coverage_totals.rb` (it already exists).
Put the per-gem table in the release notes or `docs/`. Decide on a ratchet only after seeing which gems are low.

**How to prove the fix.** A dated table with one row per gem (32 rows) exists and names its commit.

---

### 7. The linter todo file silences 4,021 whole files across 219 rules

**What is wrong.** The pipeline runs the linter (RuboCop) and it reports zero offenses. That zero is reached
with a generated todo file that excludes whole files from individual rules. An excluded file is exempt from
that rule forever, including for code added to it tomorrow.

**Evidence.** Counted with
`awk '/^[A-Z][A-Za-z]*\/[A-Za-z]*:/{cop=$1} /^    - /{n[cop]++} END{...}' .rubocop_todo.yml`:

- 219 rules have exclusions; 4,021 file exclusions in total; 1,913 are test files and 1,861 are gem files.
- By group: Style 1,370; Metrics 1,111; Minitest 540; Layout 517; Lint 248; Naming 131; Performance 75.
- Size and complexity rules: `Metrics/AbcSize` 299 files, `Metrics/MethodLength` 279, `Metrics/PerceivedComplexity` 108,
  `Metrics/CyclomaticComplexity` 107, `Metrics/ClassLength` 98. Of 813 library files under `gems/*/lib`, 138 are
  exempt from the branch-and-assignment size limit and 124 from the method length limit.
- Bug-finding rules that are silenced: `Lint/AmbiguousBlockAssociation` 56 files, `Lint/UselessAssignment` 20,
  `Lint/ShadowedException` 7, `Lint/DuplicateBranch` 7, `Lint/UnusedMethodArgument` 49.
- The file was generated with RuboCop 1.87.0 (`.rubocop_todo.yml:3`) and last committed on 2026-10-10 (`3e1db7f3`).
- The todo-growth probe exists (`Rakefile:390-408`, `quality:rubocop`) but is in no gate (finding 5). The
  pipeline runs plain `bundle exec rubocop` (`ci.yml:38`), which honours whatever the todo file says.

**Why it matters.** Two concrete failures:

1. The 138 largest library files are the ones that most need the size limits, and they are the ones exempt.
   `gems/tamoz-agent-session/lib/tamoz/agent/session_nodes.rb` is on the method-length list, so a new 80-line
   method there passes the linter.
2. Nothing stops a pull request from adding its own file to the todo list. `.rubocop.yml:3` says "Never add an
   exclusion merely to pass CI", but only a human reviewer enforces that.

`Lint/AmbiguousBlockAssociation` deserves a special look. It is the rule for a block that binds to the wrong
call. The suite wrote its own audit for one form of this (`assert rows.all? do … end`,
`test/test_source_audit_test.rb:65-72`) after it bit. The general rule is switched off in 56 files.

**Deep dive.** Per-file exclusion was chosen on purpose (`.rubocop.yml:33-37`: "auto-gen writes Exclude debt
instead of Max overrides"). It makes the zero easy to hold, and the quality program meant to shrink the list
slice by slice. The list last moved ten weeks ago.

**Recommended fix.** Three small steps, in order of value:

1. Add the todo-growth check to the pipeline as a line count, not the heavy regeneration probe: one step in
   `ci.yml` that fails if `grep -c "^    - " .rubocop_todo.yml` is above a number committed beside it (4021 today).
   That is a real ratchet for the cost of one line.
2. Clear the 248 Lint exclusions first. They are bug-finding rules, and they are the smallest group. Per the
   owner's lint rule: `rubocop -a`, leftovers to a small-model subagent.
3. For the Metrics exclusions, leave them; they are honest debt. Do not build tooling around them.

**How to prove the fix.** A pull request that adds one line to `.rubocop_todo.yml` goes red. After step 2,
`grep -c "^Lint/" .rubocop_todo.yml` is 0.

---

### 8. Skipped tests and "pending gap" warnings are invisible in a green gate

**What is wrong.** The everyday gate captures each shard's output and prints it only when the shard fails. On
a green run the per-shard summary lines (with the skip counts) and every warning printed by the tests are
thrown away. The suite uses skips on purpose to mark known gaps, so the gate hides the very list it was
designed to show.

**Evidence.**

- `Rakefile:257-261`: `output, status = Open3.capture2e(...)` then `failures << [files, output] unless status.success?`.
  Nothing else reads `output`.
- `Rakefile:292`: the only green line is `test_parallel: N files across W workers + S serial — all passed`.
- The pending-gap helpers turn a failing row into a skip and print a list at exit:
  `test/support/memory_spec.rb:16-20` (`Minitest.after_run do ... warn "memory spec PENDING #{row}: ..."`),
  and the same in `test/support/subagent_spec.rb` and `test/support/topology_spec.rb`.
- `test/skills_lint_test.rb:44`: "A bundled skill ships with an eval pack; one without is a pending gap, printed, never a silent pass."
- Reproduction: `ruby -Itest test/skills_lint_test.rb -v` →
  `pending gap: 1 bundled skill(s) without an eval pack: bundled/skill-authoring` and `3 runs, 23 assertions, 0 failures, 0 errors, 1 skips`.
  That gap is live today, and `rake ci` prints nothing about it.
- `ruby -Itest test/memory_spec_test.rb` → `16 runs, 81 assertions, 0 failures, 0 errors, 0 skips` (no memory row is pending today).

**Why it matters.** The design promise is "guarantee or pending gap, never a silent green". Through the gate
it is a silent green. There is a sharper edge too. In `test/support/memory_spec.rb:32` the errors that count
as a gap include `NoMethodError` and `ArgumentError`. For a row not yet in the "met" list, a renamed method or
a changed signature turns into a skip, not a failure. With skips hidden, a pending row whose test has rotted
looks the same as one that is honestly pending. (`subagent_spec.rb:24` is stricter: only a failed assertion
or a Tamoz error counts. That is the better list.)

The helper itself exists three times: `spec_row` in `test/support/memory_spec.rb:34-45`,
`test/support/subagent_spec.rb:26-37` and `test/support/topology_spec.rb:18-29`. The three bodies are the same
twelve lines apart from the module name and the error list. That is how the error lists drifted apart.

Platform skips are hidden the same way. On the pipeline, any test that skips because a tool is missing
(Node at `test/talk_client_js_test.rb:23`, a sandbox at `test/m2_evidence_test.rb:44`) leaves no trace.

**Recommended fix.** In `Rakefile`, inside `test_parallel`, keep each shard's output and on success print two
things: the summed skip count, and every line matching `/PENDING|pending gap|BLOCKED/`. About six lines of
rake code, in the block at `Rakefile:253-263`. Separately, shorten `GAP_ERRORS` in
`test/support/memory_spec.rb:32` to match `subagent_spec.rb:24`. If someone touches these files anyway, the three
`spec_row` copies can become one method that takes the met list and the pending hash; that is optional.

**How to prove the fix.** `rake ci` on today's tree prints the `bundled/skill-authoring` gap and "1 skips".

---

### 9. The written description of the gates is wrong in three places

**What is wrong.** Three documents that agents are told to trust describe gates that do not match the code.

**Evidence.**

1. `AGENTS.md:19`: "`rake ci` includes enola. CI runs neither enola nor RuboCop, so only your local run checks them."
   The pipeline has run RuboCop since commit `14c63ca0` (2026-11-04, "style: RuboCop to zero offenses; CI runs RuboCop"):
   `ci.yml:38` is `- run: bundle exec rubocop`. The true asymmetry today is the reverse: the pipeline runs the
   whole-repository linter and `rake ci` does not (`Rakefile:546` has no linter task). A local `rake ci` can be
   green while the pipeline is red on a lint offense in a file you did not list by hand.
2. `docs/QUALITY_PROGRAM_STATE.md:156`: "ci includes the fast ratchets (rubocop gate, reek drift, enola)".
   `Rakefile:546` includes only the architecture check. Still open since the functionality audit of 2026-09-15,
   which called this claim false.
3. `.agent/rules/testing.md:124`: "Add the ordinal and checksum (`Tamoz::SQLite::Migrator::MIGRATION_<n>_CHECKSUM` …)".
   `grep -rn "MIGRATION_[0-9]*_CHECKSUM" gems/tamoz-sqlite/lib` finds nothing. The migrator now has one schema
   file and one constant, `SCHEMA_CHECKSUM` (`gems/tamoz-sqlite/lib/tamoz/sqlite/migrator.rb:28`).

**Why it matters.** `AGENTS.md` overrides everything else for an agent. An agent that reads line 19 concludes
that a lint failure cannot break the pipeline and that the full linter is optional. It then lints only changed
files (line 12 of the commands block) and is surprised by a red pipeline, or worse, wastes a run. Item 3 sends
an agent looking for a constant that does not exist during a migration change, the riskiest kind of change.

**Recommended fix.** Three one-line edits:

- `AGENTS.md:19` → "`rake ci` includes enola and not RuboCop. The pipeline runs RuboCop on the whole repository
  and `rake ci`, but it has no enola and no slow lane: only your local run checks those."
- `docs/QUALITY_PROGRAM_STATE.md:156` → state what `Rakefile:546` runs.
- `.agent/rules/testing.md:124` → name `SCHEMA_VERSION` and `SCHEMA_CHECKSUM`.

`test/agents_md_test.rb` guards parts of `AGENTS.md`; it has no assertion on this sentence
(`grep -n "RuboCop\|enola\|neither" test/agents_md_test.rb` → no hits), so the edit is free.

**How to prove the fix.** Read the three lines against `ci.yml` and `Rakefile:546`.

---

### 10. Leak tests guard seven gems; none guards the SQLite tables

**What is wrong.** The owner rule is that a gem uses another gem only through its facade, "never its stores,
tables, key layouts". The leak tests cover the internals of a few gems. There is no leak test for the largest
gem's tables, and SQL outside that gem names them.

**Evidence.**

- Leak tests found (`grep -lE "gems/\*/lib|gems/\*\*/" test/*_test.rb`): `memory_boundary_test.rb` (memory
  internals only; one test), `approval_boundary_test.rb` (22 lines), `profile_boundary_test.rb` (21 lines),
  `research_boundary_test.rb`, `skills_boundary_test.rb`, `talk_boundary_test.rb`, `file_facades_boundary_test.rb`,
  `channel_dependency_test.rb`, `channel_kind_containment_test.rb`. That is seven gems or themes out of 32 gems.
- `test/memory_boundary_test.rb:9-14`: the patterns are all memory-specific
  (`/tamoz_memory_(?:index|fts)/`, `Memory::(?:Surface.project_scope|…)`), and `OWNERS` lists the memory and
  SQLite gems, so it says nothing about other tables.
- `grep -rnE "(FROM|INTO|UPDATE|JOIN) +tamoz_[a-z_]+" gems/*/lib --include='*.rb' | grep -v "^gems/tamoz-sqlite/"`
  → 16 hits: 10 in `gems/tamoz-evals-runner` (for example
  `benchmark/openclaw_durable_cli_adapter.rb:254`: `FROM tamoz_effects`, and `:940`: `FROM tamoz_effects AS e`)
  and 6 in `gems/tamoz-agent-memory` (for example `memory/lifecycle.rb:145`: `FROM tamoz_store_heads h`).
  `tamoz_effects` is otherwise named in 13 files of the SQLite gem and nowhere else.
- The other two enforcers are not on the pipeline: enola is skipped (finding 3) and
  `dependency_isolation_test.rb` is serial (finding 1).

**Why it matters.** The effect journal table (`tamoz_effects`) is the heart of the durability rule (ADR-016).
If the SQLite gem renames a column there, an evaluation adapter in another gem breaks, and no test says
"you crossed a boundary"; it just fails somewhere in a benchmark run. Whether the two readers are sanctioned
exceptions (an evidence reader that must read raw rows on purpose, and memory's own SQL store) I did not
establish. The point for this area is that no test records the decision either way. The memory test has a
`SEEDERS` allow-list for exactly this purpose (`memory_boundary_test.rb:16`); the SQLite tables have none.

**Recommended fix.** One new test file of about 20 lines, copied from `memory_boundary_test.rb`:
`test/sqlite_boundary_test.rb`, pattern `/\b(?:FROM|INTO|UPDATE|JOIN)\s+tamoz_/`, owner `gems/tamoz-sqlite/`,
with an explicit allow-list naming the files the owner accepts. Do not write a general "all gems" framework.
The allow-list makes today's 16 reaches a recorded decision and makes the seventeenth a red test.

**How to prove the fix.** Add `SELECT 1 FROM tamoz_effects` to any file in `gems/tamoz-tools/lib`; the new test
must fail and name the file and line.

---

### 11. 30 real `sleep` calls in the everyday lane

**What is wrong.** The first line of `.agent/rules/testing.md` is "Inject the wait; never `sleep`." The
everyday lane has 30 lines with a real `sleep` (75 in all of `test/`). Most are fine (a child process told to
sleep so the test can kill it, or a 10 ms poll with a deadline). Four are fixed waits for a wall-clock expiry,
which is the flaky kind, and one is a fixed settle wait.

**Evidence.** Script over the everyday-lane files: `l =~ /\bsleep[ (]/ && l !~ /sleeper/` → 30 lines. The four
that wait on wall-clock expiry:

- `test/agent_unattended_policy_test.rb:132-133`: `# Expiry is checked against the worker wall clock; 0.3 s is 50% past the ask timeout.` / `sleep 0.3`
- `test/sqlite_crash_recovery_test.rb:82` and `:121`: `sleep 0.12` right after `assert status.signaled?`, waiting
  for the killed child's claim to run out before the recovery opens the store.
- `test/agent_mode_switch_kill_matrix_test.rb:39`: `sleep 0.25` between a killed worker and the second runtime.
- The settle wait: `test/talk_http_test.rb:123`: `sleep 0.1` before asserting the connection cap.

Also at `test/agent_unattended_policy_test.rb:134-137`: a leftover debug block,
`if ENV['TAMOZ_DEBUG'] warn('DIAG ev=' + ...)`, inside a test.

**Why it matters.** The repository has already paid for this once. `.agent/rules/testing.md:80-86` describes
lease tests that failed on a loaded runner "on `main` as well as on branches" because a 0.1–0.2 s lease
expired too early. A 0.3 s sleep against a 0.2 s timeout has a 0.1 s margin; the lesson file itself says one
run varies about ±30% and the runner is twice as slow.

**Recommended fix.** Only for those five lines: replace the fixed sleep with the retry-until-deadline
loop the suite already has (`eventually` in `test/support/talk_fixtures.rb:34-41`, or
`test/support/thread_readiness.rb`), or pass a clock where the code under test accepts one. Leave the other 25
alone. Delete the debug block.

**How to prove the fix.** Run each of the four files (policy, crash recovery, mode switch, talk) ten times with `SEED` varied while another full `rake ci`
runs in a second terminal (a loaded machine). Zero failures.

---

### 12. Half-finished move to the shared scripted model

**What is wrong.** A shared scripted model for tests exists (`test/support/scripted_generation.rb`). Twenty test
files define a nested `class ScriptedModel`. Nine are the two-line form that inherits the shared one. Eleven
still carry their own 11-to-25-line copy.

**Evidence.** `grep -ln "^\s*class ScriptedModel" test/*_test.rb` → 20 files. The 11 hand-rolled copies:
`agent_change_evaluation_test.rb` (13 lines), `agent_durable_routing_test.rb` (17), `agent_non_ascii_session_test.rb` (11),
`agent_repair_evaluation_test.rb` (13), `agent_request_routing_test.rb` (17), `agent_runtime_test.rb` (16),
`agent_session_adaptive_test.rb` (17), `agent_session_operations_test.rb` (25), `agent_skills_toolbox_test.rb` (11),
`self_healing_live_turn_test.rb` (12), `websearch_egress_test.rb` (19). Example of the copy
(`test/agent_change_evaluation_test.rb`): `def generate(stage:, system:, prompt:) @calls << {stage:, system:, prompt:}; @responses.fetch(stage).shift || raise("missing #{stage} response") end`,
which is `ScriptedGeneration::QueueModel` (`test/support/scripted_generation.rb:17-32`) almost word for word.

Other repeated helper names across test files (`grep -rhoE "^\s+def [a-z_]+" test/*_test.rb | sort | uniq -c`):
`with_workspace` in 10 files, `with_engine` in 10, `build_session` in 10, `write_profile` in 8, `with_store` in 7,
`with_runtime` in 7. I did not diff those bodies.

The poll-until-deadline loop also exists five times under two names
(`grep -rnE "def (eventually|wait_until)" test`): `test/support/thread_readiness.rb` (`wait_until`),
`test/support/talk_fixtures.rb:34` (`eventually`), `test/support/talk_chat_eval.rb` and
`test/support/telegram_chat_eval.rb` (`wait_until`), plus private copies in `test/agent_worker_test.rb` and
`test/concurrency_drain_test.rb`.

**Why it matters.** When the model interface changes (a new keyword on `generate`), eleven copies must change
by hand, and the ones that are missed fail with an `ArgumentError` far from the cause. It is about 170 lines.

**Recommended fix.** In each of the 11 files replace the body with
`class ScriptedModel < ScriptedGeneration::QueueModel; end` (keep the nested class name: `.agent/rules/testing.md:102-104`
explains the class name is part of the recorded effect identity). One commit, no behaviour change. For the wait loops: the two private copies in test files can call
`test/support/thread_readiness.rb`; leave the eval harness copies, they run outside the suite.

**How to prove the fix.** The 11 files pass one at a time; `rake ci` stays green.

## What is good here (short)

- **Tests almost never lack an assertion.** A Prism scan of all 4,017 test methods, following calls into local
  helpers, found one without an assert call (`test/talk_http_test.rb:99`), and that one still fails by raising
  from `eventually`. `grep` for `assert true` finds only a string inside a fixture.
- **The suite audits itself.** `test/test_source_audit_test.rb` catches blocks that bind to `assert` and never
  run; `TestSuite.validate_runnable_methods!` (`test/support/test_suite.rb:25-31`) fails on test methods hidden
  under `private`; `validate_identities!` fails on duplicate test class or method names across files.
- **Lanes are explicit and checked.** A file named in a lane that no longer exists, or named twice, fails the
  run (`test_suite.rb:41-44`).
- **The everyday gate has a wall-clock budget and a per-file cap** (`Rakefile:20-21`, `526-568`), so it cannot
  rot silently.
- **No mocking library at all.** `grep -rn "Minitest::Mock" test` and `grep -rnE "\.stub[ (]" test` both return
  zero. Tests use hand-written fakes and real stores, so "the test tests the mock" is not a pattern here.
- **Environment variables are restored.** A Prism scan found 51 methods that write `ENV`; 40 restore in the same
  method, and the rest I sampled (`test/mcp_catalog_test.rb:28-36`, `test/websearch_provider_test.rb:15-34`) save
  in `setup` and restore in `teardown`.
- **Rescues in tests do not hide failures.** `grep -rnE "rescue (StandardError|Exception)?\s*$|rescue\s+nil" test --include='*_test.rb'`
  → 15 lines. I opened seven; each is a predicate helper that returns false, a cleanup that re-raises, or part
  of a fake.
- **Skips say why.** Every `skip` I found has a reason; none is a bare skip, and none hides a known red test.
- **The lesson file (`.agent/rules/testing.md`) is unusually honest**: it records real escapes with their cause.
- **The pipeline pins its actions by commit hash and reads Ruby from `.ruby-version`.**
- Timings of three everyday files, run alone: `memory_boundary_test` 1.1 s (0.12 s of tests, the rest is
  loading every gem), `comms_gateway_test` 2.0 s (55 cases), `agent_toolbox_test` 2.7 s (63 cases).

## Not checked (be honest)

- I did not run `rake ci`, `rake ci_full` or the whole suite, so I do not know today's real wall clock or
  whether the slow lane is green at this commit.
- I did not check whether the 45 slow and serial files pass on a Linux hosted runner (finding 1's fix assumes they do or skip cleanly).
- I did not check the repository's branch protection settings, so I do not know which checks are required to merge.
- I did not check how enola is distributed or whether it can be installed on a hosted runner.
- I did not parse `coverage/.resultset.json` (87 MB, dated 4 October) for per-gem numbers: it is stale and likely partial.
- Mapping "which tests cover each of the five largest gems" was only attempted coarsely. Test file counts by
  name: `sqlite_*` 27 files; command-line (`agent_cli*`, `cli_*`) 27; evaluation runner and benchmark 21;
  `agent_session*` 8; `agent_*` 83. Tests reach gems through facades, so a name match cannot prove a file is
  untested. A fresh coverage run (finding 6) is the real answer.
- Order dependence and shared global state: environment writes look restored (see above), but 5 of the 11
  methods without an in-method restore were not opened, and I did not run any file under several seeds.
  The 114 uses of `Time.now` and 14 of `Timeout.timeout` in `test/` were counted, not read.
- Tests that assert on their own fake: not examined beyond the no-assertion scan and the mock-library grep.
  The 98 uses of `define_singleton_method` in `test/` (12 in `test/capability_host_test.rb`) were not read.
- `test/support/` (108 files, 14,938 lines) was not reviewed for helpers that duplicate each other, beyond the scripted model.
- `script/regenerate_quality_baseline` and `script/quality/*` were not read.
- `documentation/governance/testing-standard.md` and `docs/test-quality/*` were only searched, not read in full.
