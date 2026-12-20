# Architecture and gem boundaries — deep audit, 2026-12-19

## What I read and ran

- The architecture map tool (enola), refreshed on this branch (`studio-runtime-requests`): 19,818 facts, 283 findings.
- Two throwaway scripts (kept outside the repo) that build a gem-to-gem graph from `require` lines and from constant
  references, then compare it with each gem's declared dependencies.
- `gems/gemspec_helper.rb`, every `gems/*/*.gemspec`, `gems/tamoz-core/lib/tamoz/core.rb`, the four canonical-JSON
  files, `test/dependency_isolation_test.rb`, and the candidate-lifecycle files in the self-improvement gem.
- Git history of fix commits for the last three months (78 commits).

Numbers: 32 gems, 108,730 lines of library code, 543 test files with 108,455 lines.

## Summary table

| # | Finding | Severity | Confidence | Effort |
|---|---|---|---|---|
| A1 | The self-improvement gem uses the profile gem but does not declare or load it | High (for publishing) | Confirmed by reproduction | S |
| A2 | The candidate lifecycle (504 lines) has no caller outside tests | Medium | Confirmed by reading | S to delete, L to wire |
| A3 | Five separate "canonical JSON" writers with different rules | Medium | Confirmed by reproduction | M |
| A4 | Six copies of the same deep-freeze helper | Low | Confirmed by reading | S |
| A5 | About 50 library methods are called only from tests | Medium | Sampled: 12 of 23 confirmed | M |
| A6 | Comments: 9% of library lines, against a "default to none" rule | Low | Confirmed by counting | M (mechanical) |
| A7 | Gem dependencies that are declared but not used | Low | Confirmed by reading (4 cases) | S |
| A8 | A name map in the core gem keeps old class names alive | Low | Confirmed by reading; intent unclear | S |
| A9 | Four files over 1,000 lines | Medium | Confirmed by counting | L |
| A10 | Bug fixes cluster in the command-line gem | Info | Confirmed from git history | — |
| A11 | The architecture map tool is three versions behind and its snapshot was 11 days old | Low | Confirmed | S |

No gem-to-gem dependency cycle exists. That is a real strength for a repository with 32 gems.

## Findings

### A1. The self-improvement gem uses the profile gem but does not declare or load it

**What is wrong.** `tamoz-agent-improvement` calls classes that live in `tamoz-agent-profile`. Its gemspec does not list
that gem, and its entry file does not load it. Installed on its own, the gem breaks the first time that code runs.

**Evidence.**

- `gems/tamoz-agent-improvement/lib/tamoz/agent/improvement/candidate_proposal.rb:61` — `Profile::Transition.new(`
- `gems/tamoz-agent-improvement/lib/tamoz/agent/improvement/candidate_lifecycle.rb:254` — `Profile::Transition.new(`
- `gems/tamoz-agent-improvement/lib/tamoz/agent/improvement/candidate_policy.rb:51` — `Profile.from_authority(...)`,
  and line 57 `rescue Profile::ValidationError`.
- `gems/tamoz-agent-improvement/tamoz-agent-improvement.gemspec` declares only `tamoz-agent-kernel`,
  `tamoz-agent-memory`, `tamoz-research`.
- `gems/tamoz-agent-improvement/lib/tamoz/agent_improvement.rb:6-8` requires only those three.

Reproduction: I loaded `tamoz/agent_improvement` with every gem on the load path except the profile gem. The gem
loaded, then `Tamoz::Agent::Profile::Transition` raised `NameError: uninitialized constant`.

**Why it matters.** The README says each gem is independently publishable. Someone who installs only this gem gets a
crash at run time, not at install time. Inside this repository nobody sees it, because the test load path contains
every gem (`test/dependency_isolation_test.rb` builds its load path from all gem roots).

**Deep dive.** The gems autoload their constants (Zeitwerk). A constant from another gem resolves only when that
gem's entry file was required by somebody. In the full agent, `tamoz-agent` requires the profile gem first, so the
constant is there by luck of load order. The existing isolation test checks four gems (graph, research, skills, comms)
by name. It does not check the rule in general.

**Recommended fix.** Two lines: add `tamoz-agent-profile` to the gemspec dependencies and `require "tamoz/agent_profile"`
to the entry file. The profile gem depends only on the kernel and core gems, so this adds no cycle. But see A2 first:
the code that needs the profile gem has no production caller, so deleting it is the smaller fix.

**How to prove the fix.** One general test instead of one per gem: for each gem, start a child Ruby whose load path
holds only that gem and the gems its gemspec reaches, eager-load it, and scan its files for constants owned by a gem
outside that set. This would fail today on the improvement gem. It also replaces the four hand-written cases.

### A2. The candidate lifecycle has no caller outside tests

**What is wrong.** Four files in the self-improvement gem (504 lines) implement a full "candidate profile" lifecycle:
propose, approve, activate, apply, verify health after restart, roll back. Nothing in the running agent or the command
line calls it.

**Evidence.**

- `candidate_lifecycle.rb` (271 lines), `candidate_policy.rb` (119), `candidate_proposal.rb` (72),
  `research_budget_tuner.rb` (42).
- `grep -rn CandidateLifecycle gems/*/lib` finds its own file and one comment in `research_budget_tuner.rb:7`.
- `ResearchBudgetTuner` has no reference in any `lib` directory; only two test files use it.
- The command line reaches the gem through `Improvement::Generator`, `EvaluationReport`, `Promotion`, `Heuristic` and
  `Provenance` only (`cli_improvement_commands.rb:40`, `cli_improve_promote_commands.rb:45-91`).
- The map tool lists `CandidateLifecycle#activate!`, `#apply!`, `#approve!`, `#restart_health_verify!`, `#rollback!`
  as "called only from specs".

**Why it matters.** This is the code that causes A1. It is tested and kept green, so it costs maintenance, but a user
cannot reach it. It also makes the self-improvement feature look more finished than it is.

**Recommended fix.** The owner rule says complexity that is not needed now goes to a future plan, not into code.
Either wire it to a command-line verb with a plan and a test through the real path, or delete the four files and
their tests and keep the design in a plan document. Deleting also removes A1.

**How to prove the fix.** A test that fails when a public class in a gem's `lib` has no reference outside its own
gem's tests (see A5 for the general form).

### A3. Five separate "canonical JSON" writers with different rules

**What is wrong.** Canonical JSON is the fixed text form used before hashing, so that the same value always gives the
same digest. The repository has five writers. Their rules differ.

| Writer | File | Key order | Unicode | Floats | Duplicate keys after normalizing |
|---|---|---|---|---|---|
| Core (RFC 8785, the published standard) | `gems/tamoz-core/lib/tamoz/core/jcs.rb` | UTF-16 code units | untouched | standard number form (`1.0` → `1`) | kept apart |
| Evals | `gems/tamoz-evals/lib/tamoz/evals/canonical_json.rb` | Ruby string order | normalized (NFC) | refused | refused with an error |
| MCP client | `gems/tamoz-mcp/lib/tamoz/mcp/canonical_json.rb` | Ruby string order | normalized, invalid bytes dropped | Ruby form (`1.0`) | **silently overwritten** |
| SQLite boundary registry | `gems/tamoz-sqlite/lib/tamoz/sqlite/boundary_registry.rb:478-492` | Ruby order | untouched | Ruby form | n/a |
| Benchmark comparison | `gems/tamoz-evals-runner/lib/tamoz/evals/benchmark/comparison_executor.rb:63` | own rule | — | — | — |

Reproduction, same input into each:

- Two keys that differ only by Unicode form (`"é"` as one character, and as `e` plus an accent). The MCP writer gives
  the same output for the two-key object and for a one-key object. The evals writer refuses. The core writer keeps both.
- Keys `U+FFFF` and `U+10000`: core sorts `10000` first, evals sorts `ffff` first.
- `{"x": 1.0}`: core writes `1`, the MCP writer writes `1.0`.

**Why it matters.** Each writer feeds its own digests today, so nothing breaks yet. The risk is the next change: a
digest made by one writer and checked by another will not match, and the mismatch shows up as a "tampered" error far
from the cause. The MCP writer's silent overwrite matters more: it is used for the tool catalog digest
(`catalog.rb:194`, `catalog_entries.rb:105`) and for the effect key of a tool call (`invocation.rb:113`). A tool
server that sends two schema properties whose names collide after normalizing gets one of them dropped without any
error.

**Deep dive.** The comment in the MCP file says the copy is deliberate because the MCP gem may not depend on the evals
gem. But the MCP gem already depends on the core gem, which holds the standard writer. So the stated reason does not
require a copy.

**Recommended fix.** Keep the core writer as the one for anything hashed. In the MCP gem, replace `dump` with the core
writer and keep `normalize` only as input cleaning, and make a key collision an error as the evals writer does. Any
change to digests is fine before 1.0 (a database may be reset). The evals writer has a different, documented contract
(no floats); leave it, but state in one line that it is not the wire rule. The two small private ones can call the
core writer.

**How to prove the fix.** A test that gives the colliding-key object to the MCP catalog and expects a validation
error. It passes silently today.

### A4. Six copies of the same deep-freeze helper

**Evidence.** `gems/tamoz-core/lib/tamoz/core/json_values.rb:13` is the shared one. Copies:
`gems/tamoz-evals/lib/tamoz/evals/deep_freeze.rb:5`, `gems/tamoz-mcp/lib/tamoz/mcp/canonical_json.rb:23`,
`gems/tamoz-agent-profile/lib/tamoz/agent/profile.rb:335`,
`gems/tamoz-agent-capabilities/lib/tamoz/agent/mcp_capability_source.rb:193`,
`gems/tamoz-sqlite/lib/tamoz/sqlite/boundary_source_audit.rb:608`. One more,
`gems/tamoz-agent-capabilities/lib/tamoz/agent/probe_catalog.rb:240`, already forwards to the core helper.

**Why it matters.** Small, but they already differ: the evals copy also freezes hash keys, the MCP copy does not. All
five gems depend on the core gem (the evals gem declares it), so none of them needs its own.

**Recommended fix.** Replace each copy with `Tamoz::Core.deep_freeze`. One commit, no behavior change expected; check
the key-freezing difference in the evals gem first.

### A5. About 50 library methods are called only from tests

**What is wrong.** The map tool reports 50 methods "called only from specs" and 51 functions and classes with no
caller at all. I checked 23 by searching `lib`, `bin`, `apps`, `script` and `test`.

**Evidence (references outside the definition: library / tests).**

| Method or class | Library | Tests |
|---|---|---|
| `WorkerRuntime#adopt_child_task` | 0 | 2 |
| `WorkerRuntime#canonical_session` | 0 | 1 |
| `CandidateLifecycle#restart_health_verify!` | 0 | 2 |
| `Promotion#assert_rolled_back_byte_identical!` | 0 | 2 |
| `SelfHealingCoordinator#remediate` | 0 | 5 |
| `WitnessGateway#signature_ok?` | 0 | 1 |
| `SQLite::Adapter#purge_thread` | 0 | 4 |
| `SQLite::Adapter#tombstone_thread` | 0 | 10 |
| `Stream::ApprovalRelay#submit_decision` | 0 | 12 |
| `Tamoz.finalize_configuration!` | 0 | 1 |
| `Healing::PromotionGate.promotable?` | 0 | 4 |
| `Scheduler::MisfireLimitReachedError` | 1 (its definition site only) | 1 |

Eleven others I sampled do have a library caller (for example `integrity_check`, `next_fire_at`,
`verify_egress_binding!`), so the tool's list is a list of leads, not a verdict.

**Why it matters.** Two different problems hide here. Some are features that are built but not connected, such as
`SelfHealingCoordinator#remediate` and `ApprovalRelay#submit_decision`: the tests are green, and the product does not
do the thing. Others are data-safety operations with no way to reach them, such as `purge_thread` and
`tombstone_thread`: a user cannot delete a conversation's data from the command line. Report
`08-memory-context-healing-cli.md` looks at the wiring of memory, healing and improvement in detail.

**Recommended fix.** Go through the tool's list once (`query_insights` with the `dead-methods` and `dead-code`
explainers). For each entry decide: connect it to a real entry point, or delete it with its tests. Then keep the count
from growing: add the count of "called only from tests" to the everyday gate as a number that may not rise.

### A6. Comments: 9% of library lines

**Evidence.** Counting lines that start with `#` in `gems/*/lib` (leaving out the frozen-string line and linter
directives): 9,736 of 108,730 lines (9.0%). There are 1,300 comment blocks of three lines or more, 7,437 lines in
total. 213 comment lines cite a plan or decision code such as `P16:` or `ADR-016`. Highest share: profile gem 22.5%,
scheduler 20.5%, comms 19.3%, self-improvement 17.6%, healing 17.1%.

Example, `gems/tamoz-core/lib/tamoz/core.rb:32-37`: six lines that tell the history of a move ("P16: the D-7 taxonomy
classes moved into tamoz-core, but ...").

**Why it matters.** `AGENTS.md` says: default to no comments, one or two lines for a real "why", no narrative of past
changes, no decision-record citation as decoration. Most of these blocks predate the rule. They go stale, and they
teach new code to copy the style.

**Recommended fix.** Do not hand-edit 1,300 blocks. Give it to a small-model agent gem by gem, with one rule: keep a
block only if it states a safety rule or a rejected alternative, and cut it to two lines. Start with the five gems
above. A simple gate (maximum comment-block length for new code) stops regrowth.

### A7. Gem dependencies declared but not used

**Evidence (searching the gem's `lib` for any constant or require of the declared gem).**

- `tamoz-evals-runner` declares 17 gems. No use found of `tamoz-agent-capabilities`, `tamoz-agent-healing` or
  `tamoz-mcp` in its `lib`; `tamoz-agent-profile` appears once.
- `tamoz-research` declares `tamoz-core`; one reference in total.
- `tamoz-agent-session` declares `tamoz-agent-healing`; one reference.
- `tamoz-agent` declares `tamoz-agent-improvement`; one reference.

**Why it matters.** Small today. Each unused edge makes the gem harder to install alone and hides the real graph. The
evals-runner gem is the main case: its gemspec pulls in nearly the whole agent.

**Recommended fix.** Remove the three unused edges from the evals-runner gemspec, then run the complete gate, since
packaging is only checked there. The general test from A1 can also report "declared but unused".

### A8. A name map in the core gem keeps old class names alive

**Evidence.** `gems/tamoz-core/lib/tamoz/core.rb:38-42`:

```ruby
TOOL_ERROR_CLASS_NAMES = {
  "Tamoz::Core::ToolError" => "Tamoz::Agent::ToolError",
  "Tamoz::Core::ToolArgumentError" => "Tamoz::Agent::ToolArgumentError",
  "Tamoz::Core::ToolPolicyError" => "Tamoz::Agent::ToolPolicyError"
}.freeze
```

The classes moved to the core gem. Every stored record and every error shown to the model still writes the old names.

**Why it matters.** The project rule before 1.0 is no backward compatibility and no aliases (the decision record on
compatibility, ADR-059). This map is an alias applied at three write sites. It also puts the name of a higher gem
(`Tamoz::Agent`) inside the lowest gem.

**Open question for the owner.** If the old names are kept on purpose so the model sees a stable error name, say so
in the decision record and keep the map. If not, delete the map and write the real class names. I did not check
whether a benchmark digest pins these names; check that before deleting.

### A9. Four files over 1,000 lines

**Evidence.** `gems/tamoz-agent/lib/tamoz/agent/worker.rb` 1,446 lines; `gems/tamoz-agent/lib/tamoz/agent/worker_runtime.rb`
1,358; `gems/tamoz-stream/lib/tamoz/stream/situation_request.rb` 1,058;
`gems/tamoz-evals-runner/lib/tamoz/evals/benchmark/openclaw_durable_cli_adapter.rb` 1,023. Nineteen more files are
between 500 and 830 lines.

**Why it matters.** The worker and its runtime hold the rules this project cares about most (leases, pinned authority,
recovery). A 1,400-line class is hard to review for exactly those rules. Report `02-agent-runtime.md` covers what is
inside them.

**Recommended fix.** Follow the project's own method: move first, then simplify. Do not split by line count; split
where report 02 names a seam.

### A10. Bug fixes cluster in the command-line gem

**Evidence.** In the 78 fix commits of the last three months, the most-changed functions are
`CLISessionCommands#work_harness` (4 fixes), `CLI::OneShot#initialize` (3), `CLI::PromptAdapter#approve_tool` (3),
`SessionWork#intake` (3), `WorkResearch#verdict` (3), `Websearch::RecordedWeb#recorded` (3). Ten of the top fifteen
are in `gems/tamoz-agent-cli`.

**Why it matters.** It tells you where the next bug is likely to be. The command-line gem is 6,835 lines and sits at
the top of the dependency graph (it reaches 24 other gems). Tests there pay back fastest.

### A11. The architecture map tool is behind

**Evidence.** The tool reported: "A newer enola is available (v0.5.9; this server runs v0.5.6)", and before I
refreshed it: "graph is 11d old; commit moved". After the refresh the finding count went from 279 to 283.

**Why it matters.** `rake ci` relies on this tool, and continuous integration does not run it. A stale snapshot means
the local gate grades against an old picture. The upgrade is the owner's decision; I did not upgrade it.

## What is good here

- No dependency cycle between gems, checked two ways (require lines and constant references).
- No constant is defined by two gems.
- The storage gem implements the store interfaces that other gems define, so the feature gems do not depend on SQLite.
- Gem versions are pinned to each other exactly, and the gemspec helper ships only library code and named contract
  files.
- One small cycle exists inside the core gem (`tamoz` and `tamoz/core` folders). It is harmless.

## Not checked

- I did not run `rake ci` or the complete gate.
- The "declared but unused" check reads `lib` only. A gem used only from an executable or through a string name
  (the way the command line loads the Telegram and voice channels) would look unused.
- The constant-reference graph is a text scan. It can miss a constant built from a string.
- I sampled 23 of roughly 100 "dead" leads. The rest are unverified.
