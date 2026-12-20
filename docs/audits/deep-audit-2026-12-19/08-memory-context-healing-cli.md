# Memory, context, healing, improvement, profiles, tracing and the command line — deep audit, 2026-12-19

Auditor 8 of 9. Read-only audit. No file in the repository was changed except this report.

## What I read (files and how much of each)

| Area | Files | How much |
|---|---|---|
| Owner rules | `AGENTS.md`, `.agent/rules/memory.md`, `.agent/rules/context.md` | all |
| Earlier work | `docs/audits/001-agent-cli-rb-audit.md` (summary, tables for the findings I re-checked), `docs/memory-learning-healing-wiring-2026-10-08/FUTURE_PLAN.md` | summary and the parts I cite |
| Memory gem | `retrieval.rb`, `access.rb`, `knowledge.rb`, `experience_groups.rb`, `limits.rb` | all |
| Memory gem | `consolidation.rb`, `admission.rb`, `lifecycle.rb` | the parts I cite only |
| Memory call sites | `tamoz-agent-session`: `session_memory.rb`, `work_memory.rb` (all); `session_work.rb`, `work_tools.rb`, `work_gate.rb`, `work_compaction.rb` (the parts that touch memory, spill and pruning) | partial |
| Memory search SQL | `tamoz-sqlite/memory_store.rb` | the query builder only (lines 28–36, 415–445) |
| Context engine | `token_meter.rb`, `pruner.rb`, `compaction.rb`, `spill.rb`, `surface.rb`, `request_header.rb`, `policy.rb` | all |
| Healing gem | file list and sizes; every caller of it from other gems (`worker.rb`, `agent.rb`, `self_healing_assessor.rb`, `self_healing_coordinator.rb`) | call sites only, not the gem's inside |
| Improvement gem | file list and sizes; every caller from other gems; `cli_improvement_commands.rb` | call sites only |
| Profile gem | `profile.rb` 150–260, `fields.rb`, `pinned_authority.rb` 20–60, digest call in `document_loader.rb` | partial |
| Tracing gems | `content_policy.rb` 1–80, `http_exporter.rb` 1–60, a search for every `rescue StandardError` | partial |
| Command line | `cli.rb`, `cli_argument_parser.rb`, `cli_memory_commands.rb`, `cli_improvement_commands.rb` (all); `cli_session_commands.rb`, `cli_session_builder.rb`, `cli_authority.rb`, `cli_start_checks.rb`, `cli_worker_commands.rb`, `cli_skills_commands.rb` (the parts I cite) | partial |
| Docs compared | `documentation/reference/cli.md`, `README.md`, `documentation/guides/agent-operator.md` line 382 | verb tables only |

Reproductions were small throwaway scripts in the scratch folder. They load one gem file and call it. No test suite, no server, no real model.

## Summary table

| # | Title | Severity | Confidence | Effort |
|---|---|---|---|---|
| 1 | Reading back a spilled tool output spills it again, so the model cannot read it | High | Confirmed by reproduction | S |
| 2 | Options typed after the verb become part of the task text (`tamoz ask fix it --allow-changes`); `tamoz ask --help` starts a real model turn | High | Confirmed by reproduction (parser) and reading | S |
| 3 | Healing: only the "classify the failure" half runs. The "repair" half (about 1,700 lines) has no caller, and the rule list is always empty | High (dead weight) | Confirmed by reading | M to wire, S to delete |
| 4 | The tracing export gem (`tamoz-otel`, 420 lines) is not loaded by anything | Medium | Confirmed by reading | S |
| 5 | Improvement gem: 580 lines (candidate lifecycle, policy, proposal, budget tuner, monitor) are reachable only from tests | Medium | Confirmed by reading | S |
| 6 | `tamoz memory consolidate` runs one memory search per stored experience before it applies its limit of 5 groups, and the groups it picks overlap | Medium | Confirmed by reproduction | S |
| 7 | `tamoz memory consolidate` records its model call in a journal that lives only in memory, so the crash-replay promise in the code is not true | Medium | Confirmed by reading | S |
| 8 | A failed write of the turn's experience is swallowed with no trace | Medium | Confirmed by reading | S |
| 9 | The worker turns tracing off silently when the trace journal cannot open | Medium | Confirmed by reading | S |
| 10 | The top of the command line turns every `ArgumentError` into "usage error, exit 64" | Medium | Confirmed by reading | S |
| 11 | `tamoz memory show` / `forget` with no ID crashes with a Ruby backtrace; `memory` and `improve` use exit code 2, which the docs define as "verification not satisfied" | Low | Confirmed by reading (error class reproduced) | S |
| 12 | Eleven verbs are missing from `tamoz --help`; eight have no row in the reference page; the operator guide names `tamoz telegram start`, which does not exist | Low | Confirmed by reading | S |
| 13 | Dead ranking branch in memory retrieval drops a better record to keep a worse one and goes over budget | Low (dead code) | Confirmed by reproduction | S |
| 14 | A profile's work limits and pinned skill apply to the worker only, not to `tamoz code --profile`; a profile's `budgets` section is checked and recorded but nothing enforces it | Medium | Confirmed by reading; owner intent not known | S–M |
| 15 | Model and session assembly still live in the command-line gem; three fake-model objects remain | Medium | Still open since audit 001 (2026-08-24) | M |
| 16 | Every remembered quote is filed as a "preference"; the turn-start brief keeps only the newest eight, so an old standing rule drops out, and one long quote can take almost the whole budget | Medium | Confirmed by reproduction | S |

## Findings

### 1. Reading back a spilled tool output spills it again

**What is wrong.** When a tool result is larger than 8,192 bytes, the work loop stores the full text and shows the model a short stub with a locator. The model is told to call `recall_output` to read the rest. But the answer of `recall_output` goes through the same size gate. The default window is 200 lines. 200 lines of ordinary log text is about 16 KB. So the answer is spilled again and the model gets a new stub with 60 lines and a new locator.

**Evidence.**

- `gems/tamoz-agent-session/lib/tamoz/agent/work_tools.rb:82-84`

  ```ruby
  text = ContextEngine::Spill.recall(@work.store, arguments['locator'], offset: arguments.fetch('offset', 1),
                                     limit: arguments.fetch('limit', 200), pattern: arguments['pattern'])
  ```
- `gems/tamoz-agent-session/lib/tamoz/agent/work_gate.rb:93` and `:115` send every direct tool answer through `result`:

  ```ruby
  when *WorkTools::DIRECT then harness_result(state, call, @tools.direct(state, context, tool_call(call)))
  def harness_result(state, call, outcome) = result(state, call, outcome.text).merge(outcome.update)
  ```
- `work_gate.rb:13` and `:383-388`: only two tools skip the spill, and `recall_output` is not one of them.

  ```ruby
  UNSPILLED = %w[read_file web_search].freeze
  ...
  return ContextEngine::Spill::Result.new(text: scrubbed, spilled: nil) if UNSPILLED.include?(name)
  ```
- `gems/tamoz-context-engine/lib/tamoz/context_engine/spill.rb:46` cuts by line count only, never by bytes:

  ```ruby
  window = numbered(lines, pattern).select { |number, _| number >= offset }.first(limit)
  ```

Reproduction (script `/private/tmp/claude-501/s/161096647215/scratchpad/spill.rb`, real `Spill` class, in-memory store):

```
tool output 160892 bytes -> spilled=true
recall_output default window: 16693 bytes, 201 lines
that window through the same gate -> spilled again=true; model sees 62 lines
single-line output: recall returns 200115 bytes; re-spilled=true; stub bytes=899
```

**Why it matters.** A test run prints 2,000 lines. The model sees the first 20 and last 40. The failure is at line 900. The model calls `recall_output` with offset 880. It gets back a stub: 20 lines, "140 lines omitted", 40 lines, and a new locator. It calls again on the new locator. Each call costs a model step and never shows the middle unless the model guesses a small `limit`. For an output that is one long line (minified JSON, a base64 blob, a single-line stack trace of 200 KB) there is no way to read it at all: every recall returns the whole line, which is spilled to an 899-byte stub. The rule file `.agent/rules/context.md` already names this trap for file reads ("the spill policy skips it by name to avoid a read → spill → read loop"). The same loop exists here for recalls.

**Deep dive.** `WorkGate#result` is the one place every tool answer becomes a surface entry. It calls `spilled_result`, which scrubs secrets and then applies `Spill#apply` unless the tool name is in `UNSPILLED`. `read_file` is exempt because the read tool bounds its own bytes. `recall_output` has a line bound but no byte bound, and is not exempt. The pruner (`pruner.rb`) later points at the same locator, so pruned results have the same problem.

**Recommended fix (least machinery).** Two small changes at existing seams:

1. Add `recall_output` to `UNSPILLED` in `work_gate.rb:13`.
2. Make `Spill.recall` bound its own answer in bytes (it already has `max_inline_bytes` as a concept): stop adding lines when the window would pass the inline limit, cut a single over-long line to the limit, and say in the header line how many lines were shown and what offset comes next. A `byte_offset` is not needed: cutting a long line with a "line N continues, N bytes not shown" note is enough for a first step.

**How to prove the fix.** A test in the work-gate tests: spill a 2,000-line result, call `recall_output` with defaults, assert the entry has `spilled: nil` and its text contains the lines asked for. A second test in the context-engine tests: `Spill.recall` on a single 200 KB line returns at most the inline limit. Both fail today.

---

### 2. Options after the verb become task text; `tamoz ask --help` runs a model turn

**What is wrong.** The global option parser stops at the first word that is not an option. For `ask`, `code`, `investigate`, `follow-up`, `redirect` and others, everything after the verb is joined into the task string. So a flag typed after the verb is not a flag. It is sent to the model as part of the task.

**Evidence.**

- `gems/tamoz-agent-cli/lib/tamoz/agent/cli_argument_parser.rb:27` — `grammar(options).order!(argv)` (`order!` stops at the first non-option).
- `gems/tamoz-agent-cli/lib/tamoz/agent/cli_session_commands.rb:428-432`

  ```ruby
  def control_value!(argv, label)
    value = argv.join(' ').strip
    raise OptionParser::MissingArgument, label if value.empty?
  ```
- `cli.rb:97-100`: the list of verbs that catch `--help` does not contain `ask`, `code`, `investigate`, `deep-research`, `memory`, `skills`, `resume`, `show`, `profile`.

Reproduction (the real `ArgumentParser`, script `/private/tmp/claude-501/s/161096647215/scratchpad/parse.rb`):

```
parse(%w[ask fix the bug --json --allow-changes])
=> [{:json=>false, :allow_changes=>false}, "ask", "fix the bug --json --allow-changes"]
parse(%w[ask --help])
=> [nil, "ask", "--help"]
```

**Why it matters.** Four concrete cases, all following from the two snippets above:

- `tamoz ask "rename the helper" --allow-changes` looks right and is what most command lines accept. Here the session starts without permission to change files, and the model receives the text "rename the helper --allow-changes". The user gets a read-only answer and does not know why.
- `tamoz code "rename the helper" --allow-changes` fails with "tamoz code needs --allow-changes or a --profile" (`cli_session_commands.rb:53-54`), while the user is looking at the flag they typed.
- `tamoz ask --help` spends a real model call on the task "--help" and creates a durable thread.
- `tamoz --profile p code "fix it" --json` prints human text to a script that expects JSON lines, and the model is asked to "fix it --json". The banner says `tamoz [global-options] [subcommand] [options] [ARGS]`, which tells the user that options after the verb are allowed.

**Deep dive.** Verbs that own an `OptionParser` (`resume`, `show`, `cancel`, `improve`, the worker verbs) parse their own flags after the verb, so behaviour differs by verb. Some of them re-accept `--json` (`cli_improvement_commands.rb:52-54` has both `accept_json(...) if respond_to?(:accept_json, true)` and its own `--json`, a sign this was patched verb by verb). The task verbs have no parser at all.

**Recommended fix.** One seam: in `ArgumentParser#parse`, after the verb is taken off, run the same global grammar over the rest with `order!` again only up to the task (flags directly after the verb), and refuse a remaining word that starts with `--` and is a known global option with a usage error that says "put options before the task, or after `--`". That keeps a task that really contains dashes possible (`tamoz ask -- --help means what?`). Add `-h/--help` right after any verb as a terminal flag that prints help. This is less code than giving each task verb its own parser.

**How to prove the fix.** Tests in `test/agent_cli_test.rb`: `run(%w[ask --help])` returns 0, prints usage and never calls the model factory; `run(%w[code fix --allow-changes])` either sets `allow_changes` or exits 64 with the hint. Both fail today (the model factory is called).

---

### 3. Healing: the repair half has no caller

**What is wrong.** The running agent uses the healing gem only to classify a failed turn. The part that plans, checks, runs and verifies a repair is never called outside tests. The rule list that would trigger a repair is created empty in both places and nothing ever adds a rule. Verdict in plain words: **partly wired** — classification is wired, remediation is an orphan.

**Evidence.**

- `gems/tamoz-agent/lib/tamoz/agent/worker.rb:64` — `healing: SelfHealingAssessor.new(rules: Healing::RuleRegistry.new)`
- `gems/tamoz-agent/lib/tamoz/agent.rb:59` — `healing_rules: Healing::RuleRegistry.new`
- `gems/tamoz-agent/lib/tamoz/agent/self_healing_assessor.rb:141` looks for a rule in that empty list: `@rules.rule_ids.filter_map { |id| @rules.fetch(id) }.find { |rule| rule.triggers?(signal) }` — always nil.
- `gems/tamoz-agent/lib/tamoz/agent/self_healing_coordinator.rb:35` — `def remediate(record, inputs)`. A search of every `lib/` folder finds no caller. Only test files call it.
- No `lib/` file outside the healing gem names `PromotionGate`, `Healing::Oracle`, `Healing::Preflight`, `Remediation::*` or `Classification::LegacyTextAdapter`.

Size of what cannot run in production: `remediation.rb` and `remediation/*` (898 lines), `preflight.rb` (223), `seams.rb` (183), `oracle.rb` (137), `legacy_text_adapter.rb` (95), `effect_identity.rb` (73), `promotion_gate.rb` (64), `scope.rb` (55): about **1,730 of 3,501 lines**. A further 730 lines (`rule.rb`, `rule_registry.rb`) are loaded but only ever hold nothing.

**Why it matters.** This is the largest block of unused code in my area, and it is the kind that looks finished. It has tests (`healing_remediation_test.rb`, `self_healing_coordinator_test.rb`), so the gate stays green and the code keeps being maintained, linted and refactored. A reader, or an agent, will believe Tamoz repairs itself. It does not: it emits one `healing.assessment` event per failed turn. The owner rule says a deferred feature is "written into a future plan … not built". Here it was built and then deferred. Also, `LegacyTextAdapter` is a "legacy" reader by name in a project whose rule is no legacy readers before 1.0.

**Deep dive.** The state was written down on 2026-10-08 in `docs/memory-learning-healing-wiring-2026-10-08/FUTURE_PLAN.md` ("the worker's `Healing::RuleRegistry` is empty, and `SelfHealingCoordinator#remediate` has no caller"). So this is **still open since the 2026-10-08 plan**, ten weeks later, on a branch that has since cut a 1.0 release candidate. The good news from reading the gem's edges: the repair path, if it is ever wired, does call the model-free effect journal (`remediation/effect_execution.rb:34` uses `EffectDispatcher.run`), caps attempts at the journal's own maximum (`rule.rb:465-469`), and has a promotion gate. So the risk "repairs applied without approval" does not exist today because no repair is applied at all.

**Recommended fix.** Pick one, and do it before 1.0:

- *Delete* (simplest, matches the rules): remove `remediation*`, `preflight`, `oracle`, `seams`, `promotion_gate`, `scope`, `effect_identity`, `legacy_text_adapter`, `SelfHealingCoordinator` and their tests. Keep `Classification`, `Matrix`, `FailureRecord`. Shrink `RuleRegistry`/`Rule` to what classification needs, or drop the `rules:` argument. Git keeps the history for the day the future plan is taken up.
- *Wire the one case the plan names*: re-queue a turn that failed because the provider was down or rate-limited. But the plan itself asks whether that is "plain retry policy (and so belongs in the worker, not healing)". If the answer is yes, deletion is still right.

**How to prove the fix.** A boundary test in the style of `test/memory_boundary_test.rb`: every public class of the healing gem must be named by at least one `lib/` file outside the gem. It fails today for eight classes.

---

### 4. The tracing export gem is not loaded by anything

**What is wrong.** `gems/tamoz-otel` (an HTTP exporter for traces, an async wrapper, an egress policy; 420 lines) is listed in the `Gemfile` and has `test/otel_test.rb`. No `lib/` file in any other gem, no `bin/` script and no gemspec requires it. Verdict: **orphan**.

**Evidence.** `grep -rn "tamoz-otel\|tamoz/otel\|OTel::"` over `gems/*/lib`, `gems/*/*.gemspec`, `apps`, `bin`, `script` returns only `Gemfile:39: gem "tamoz-otel", path: "gems/tamoz-otel"` and a comment in `script/generate_requirements_manifest:570`. The worker builds its recorder at `cli_worker_commands.rb:747-751` as a local journal only:

```ruby
DurableRecorder.new(recorder: Tamoz::Observability::Recorder::Journal.new(directory: runtime.path, role: "worker"))
```

**Why it matters.** The gem holds security-sensitive code (it reads a credential, resolves addresses, posts over the network). Unused network code is the most expensive kind to keep: it must be reviewed for every release and it protects nothing. A user who reads the gem list will expect `tamoz` to export traces.

**Recommended fix.** Delete the gem, or add the one config switch that attaches `AsyncExporter` to the worker's recorder. If export is not needed for 1.0, delete and note it in a future plan.

**How to prove the fix.** The same "every gem is required by something outside itself" boundary test as in finding 3.

---

### 5. Improvement gem: 580 lines reachable only from tests

**What is wrong.** `tamoz improve` uses `Generator`, `Heuristic`, `Provenance`, `EvaluationReport` and `Promotion`. Nothing in any `lib/` folder outside the gem uses `CandidateLifecycle` (271 lines), `CandidatePolicy` (119), `CandidateProposal` (72), `ResearchBudgetTuner` (42) or `Monitor` (79). Verdict: **partly wired** (the manual command works; the automatic lifecycle is an orphan).

**Evidence.** For each class name, `grep -rln <name> gems/*/lib` returns only files inside `gems/tamoz-agent-improvement`. (`Monitor` also matches Ruby's own `Monitor` in `worker_runtime.rb:1193` and `mcp/supervisor.rb`; those are the standard-library lock, not this class.) `candidate_lifecycle.rb:8` even describes journaled phases (`effect_runner: EffectDispatcher`) that no process ever runs.

**Why it matters.** Same cost as finding 3: tested, linted, believed. `CandidateLifecycle` is the part that would let the agent change its own behaviour; it should either be on a reviewed path or not exist.

**Recommended fix.** Delete the five files and their tests (`agent_improvement_lifecycle_test.rb`, `improvement_candidate_test.rb`), or name the caller in the future plan and wire it. `FUTURE_PLAN.md` item 3 already says conversations feed no candidate.

**How to prove the fix.** The boundary test from finding 3.

---

### 6. `tamoz memory consolidate` does one search per stored experience

**What is wrong.** The grouping step runs a full ranked memory search for every active experience record and only then keeps the first five groups.

**Evidence.** `gems/tamoz-agent-memory/lib/tamoz/agent/memory/experience_groups.rb:14-22`

```ruby
experiences = active(engine, caller)
groups = experiences.filter_map { |record| group_ids(engine, caller, record) }.uniq.first(limit)
...
related = engine.retrieval.recall(caller:, query: { terms: [task_line(record)], layer: :experience }).records
```

`active` loads every experience with no limit (the store's default limit is 100,000, `memory_store.rb:34`). Each `recall` asks for up to 200 hits (`limits.rb`, `max_lexical_hits: 200`) and reads and decrypts each hit from the store (`retrieval.rb:144-150`, one `store.get` per row). The caller passes `limit: 5` (`cli_memory_commands.rb:11`).

Reproduction with the real engine on a temporary SQLite store (throwaway probe `/private/tmp/claude-501/s/161096647215/scratchpad/groups_probe_test.rb`, run with `ruby -Itest`; 40 similar experiences from 40 sessions, `limit: 2`, counters prepended to `Retrieval#recall` and the store's `get`):

```
PROBE6 experiences=40 limit=2 groups=2 searches=40 record_reads=1640
PROBE6 groups: [["number 17", "number 35", "number 28", "number 11"], ["number 17", "number 35", "number 28", "number 2"]]
```

Two groups were asked for. Forty searches ran. The two groups share three of their four records.

**Why it matters.** Every finished chat turn writes one experience and they are kept 90 days (`limits.rb`, `experience_retention_seconds`). A bot with 50 turns a day holds about 4,500 records. One `consolidate` then runs 4,500 searches and up to 900,000 record reads to produce 5 groups. `.agent/rules/memory.md` records that a single search took 21 ms at 10,000 records, so this is minutes of work holding the runtime database, the same database the worker is writing to.

**Deep dive.** The 5-group cap exists to bound model calls, and it does. It does not bound the search work because `filter_map` is eager. Groups also overlap: record A groups with B, C, D and record B groups with A, C, D; `.uniq` only removes exact duplicates of the sorted id list, so the five groups can be near-copies of one cluster (seen in the probe above). Each near-copy is a separate model call and can produce a second knowledge record that says almost the same thing.

**Recommended fix.** Make the chain lazy: `experiences.lazy.filter_map { ... }.uniq.first(limit)`. One word. Then skip a record that is already in a chosen group, so five groups are five different clusters.

**How to prove the fix.** A unit test with a counting fake for `engine.retrieval`: 50 experiences that all pair up, `limit: 2`; assert `recall` was called fewer than 10 times. Today it is called 50 times.

---

### 7. The consolidate command's journal lives only in memory

**What is wrong.** The owner rule says a model call goes through the effect journal so that an unsafe call that got no answer stops as "unknown" and a crash can replay the recorded receipt. `tamoz memory consolidate` does call `EffectDispatcher.run`, but it hands it a new in-memory journal and a random execution id each time. So the record dies with the process.

**Evidence.**

- `gems/tamoz-agent-cli/lib/tamoz/agent/cli_memory_commands.rb:99-103`

  ```ruby
  id = SecureRandom.uuid
  Runtime::EffectContext.new(effects: Runtime::EffectsJournal.new, execution_id: "memory.consolidate.#{id}", ...
  ```
- `gems/tamoz-agent/lib/tamoz/agent/runtime/effects_journal.rb:30-33` — `def initialize; @records = {}; @monitor = Mutex.new; end`
- `gems/tamoz-agent-memory/lib/tamoz/agent/memory/consolidation.rb:150-154` promises: "a crash between the provider response and the consumed transition replays the recorded receipt on recovery instead of issuing a fresh, different result", and marks the call `safety: :unsafe` (`:171`).

**Why it matters.** The operator runs `consolidate`, the model answers, the process is killed before the knowledge record is written. The next run has a fresh journal. It calls the model again and may get a different summary. Nothing wrong is stored (the write is gated), but the comment and the rule describe a guarantee the only production caller does not give, and the model call is paid twice. It is also the template the future worker-side consolidation pass will copy.

**Recommended fix.** The memory engine already opens the runtime database (`open_memory`). Pass the durable SQLite effect journal of that same database and derive `execution_id` from the group's source ids instead of a random id. If that seam is not public, add it to the owning facade rather than reaching into the store. If the owner decides replay is not needed for an operator command, then delete the comment in `consolidation.rb` and say so.

**How to prove the fix.** A test that runs `consolidate` with a model that answers and a store that raises on the knowledge write, then runs it again with a model that raises if called: the second run must succeed from the recorded receipt. Fails today.

---

### 8. A failed experience write disappears

**What is wrong.** The method that writes "what this turn did" to memory rescues every error and returns nil. No event, no log line, no counter.

**Evidence.** `gems/tamoz-agent-session/lib/tamoz/agent/session_memory.rb:84-94`

```ruby
def record_episode_memory(state, verification)
  ...
  @configuration.memory_access.record_experience(...)
rescue StandardError
  nil
end
```

Compare `work_memory.rb:43-45`, which does the right thing for reads: `Brief.new(text: nil, event: { 'event' => 'memory_unavailable', 'reason' => e.class.name })`.

**Why it matters.** `record_experience` also runs the expiry sweep (`access.rb:65`). If the memory tables are locked, the key is wrong, or a code change breaks admission (a `KeyError` on a renamed state field would be enough), the agent stops learning and stops expiring old records, and every turn still reports success. The `state.fetch(:session)` and `state.fetch(:task)` calls sit inside the same rescue, so a plain programming error is hidden too. The owner would find out weeks later when `tamoz memory list` is empty.

**Recommended fix.** Keep the "memory must never fail a turn" intent, but return the failure as a trace event the way `brief` does (`'event' => 'memory_write_failed', 'reason' => e.class.name`) and narrow the rescue to `Tamoz::Error` plus the store's error class, so a `KeyError` or `NoMethodError` in this method still surfaces in tests.

**How to prove the fix.** A session test with a memory access whose `record_experience` raises: assert the terminal update carries the `memory_write_failed` event. Fails today (nothing is emitted).

---

### 9. The worker turns tracing off silently

**What is wrong.** If the trace journal cannot be opened, the worker swaps in a recorder that drops everything. It tells the operator only when a debug variable is set.

**Evidence.** `gems/tamoz-agent-cli/lib/tamoz/agent/cli_worker_commands.rb:747-756`

```ruby
rescue StandardError => error
  @err.puts "tamoz: observability disabled: #{error.message}" if @env["TAMOZ_OBSERVABILITY_DEBUG"]
  Tamoz::Observability::Recorder::Null::INSTANCE
end
```

**Why it matters.** The self-diagnosis verbs (`tamoz trace`, `diagnose`, `explain`, `postmortem`) read that journal. A full disk or a permission error at start means a worker runs for days with no record. When something goes wrong, `tamoz postmortem` shows nothing, and nothing ever said why. The code a few lines below (`observability_status`, `:766-771`) already states the right principle: "A broken journal is not an empty one."

**Recommended fix.** Always print the one line to standard error (drop the `if`), and include `"observability" => "disabled"` in the worker's start event so `tamoz status` can show it. Keep the fallback: tracing must not stop the worker.

**How to prove the fix.** A CLI test that starts the worker with an unwritable runtime path and asserts the warning line is on standard error without the debug variable. Fails today.

---

### 10. Every `ArgumentError` becomes a usage error

**What is wrong.** The top-level handler treats any `ArgumentError` raised anywhere below it as bad user input.

**Evidence.** `gems/tamoz-agent-cli/lib/tamoz/agent/cli.rb:137-138` and `:152-156`

```ruby
rescue OptionParser::ParseError, ArgumentError => e
  handle_usage_error(e)
...
@err.puts "tamoz: #{error.message}"
@err.puts "Try 'tamoz --help'."
USAGE_ERROR   # 64
```

The comment three lines below says the opposite intent for other errors: "Named, never widened … StoreError, LeaseLostError and ConfigurationError keep their backtraces instead of becoming a clean exit-1 line."

**Why it matters.** `ArgumentError` is what Ruby raises for a wrong number of arguments, a missing keyword, `Integer("abc")`, `Float(nil)`, a bad `Data.new`. A real defect deep in a session (for example a renamed keyword in a gem the CLI calls) reaches the user as `tamoz: missing keyword: :owner` / `Try 'tamoz --help'.` with exit 64 and no backtrace. The user re-reads the help. A supervisor that restarts on "not a usage error" does not restart. The whole durable turn runs inside this rescue, so this covers every gem, not only argument handling.

**Recommended fix.** The CLI already raises `OptionParser::*` errors for most input problems. Introduce one small class in the CLI (`UsageError < OptionParser::ParseError` is enough) for the places that raise `ArgumentError` on purpose (`cli.rb:178-179`, `validate_thread_id!` at `:245`), and remove `ArgumentError` from the rescue.

**How to prove the fix.** A CLI test with a model factory whose `generate` raises `ArgumentError, 'wrong number of arguments'`: assert the process does not exit 64 and does not print the help hint. Fails today.

---

### 11. `memory` verb: crash on a missing ID, and exit code 2 means two things

**What is wrong.**

- `tamoz memory show` and `tamoz memory forget` with no ID raise `IndexError`. `IndexError` is not in the top-level rescue list, so the user gets a Ruby backtrace.
- A bad `memory` action and a bad `improve` call return 2. The reference page defines 2 as "Incomplete — verification not satisfied" and 64 as "Usage error".
- `tamoz memory --help` opens the runtime database first, then prints the usage line and exits 2 (or exits 1 with "sources.memory is not enabled" when memory is off).

**Evidence.** `gems/tamoz-agent-cli/lib/tamoz/agent/cli_memory_commands.rb:60-66`

```ruby
when 'show' then show_memory(access, argv.fetch(0))
when 'forget' then forget_memory(access, argv.fetch(0))
...
  @err.puts 'usage: tamoz memory list [QUERY] | show ID | forget ID | consolidate'
  2
```

`cli_improvement_commands.rb:19-20`: `@err.puts 'improve: --corpus DIR is required and must exist'; return 2`. `documentation/reference/cli.md:196-200` holds the exit-code table. Reproduced: `[].fetch(0)` raises `IndexError`, and `IndexError <= ArgumentError` is false.

**Why it matters.** A script that wraps `tamoz` reads 2 as "the agent ran and the check failed", not "I typed the command wrong". The backtrace on a missing ID is the first thing a new operator will see when exploring the verb.

**Recommended fix.** Raise `OptionParser::MissingArgument, 'ID'` when the ID is absent and `OptionParser::InvalidArgument` for an unknown action (as `cmd_skills` already does at `cli_skills_commands.rb:27-28`). Both then flow to the existing exit 64 path. Add `memory` to the help-catch list or handle `--help` before `open_memory`.

**How to prove the fix.** CLI tests: `run(%w[--runtime-dir X memory show])` returns 64 with no exception; `run(%w[memory bogus])` returns 64. Both fail today.

---

### 12. Help text and reference page do not match the verbs

**What is wrong.** The dispatch table in `cli.rb:44-88` has 41 verbs (43 spellings).

- Not in the `tamoz --help` banner (`cli_argument_parser.rb:55-66`): `skills`, `memory`, `reset`, `compact`, `usage`, `context`, `think`, `verbose`, `comms`, `result`, `backup`.
- No row in `documentation/reference/cli.md`: `skills`, `reset`, `compact`, `usage`, `context`, `think`, `verbose`, `improve`. The page has a "Chat commands (sent in Telegram)" section for some of these, but not the command-line verbs of the same name.
- `documentation/guides/agent-operator.md:382` tells the operator to run "`tamoz telegram start --env-file .env`". There is no `telegram` verb in the dispatch table. That line would be read as a one-shot task: the text "telegram start --env-file .env" is sent to the model.

**Why it matters.** The verbs that let an operator see cost and context (`usage`, `context`) and manage memory are the ones hidden from help. The wrong guide line turns a setup step into a model call, because an unknown first word is a task, not an error.

**Recommended fix.** Generate the banner's verb lists from `SUBCOMMAND_HANDLERS` grouped by a small constant, so a new verb cannot be left out. Add the missing rows to the reference page. Fix the guide line (the verb is `tamoz start` or `tamoz channel …`; the owner knows which was meant). The repository already has a "second homes only `ci_full` catches" list for CLI verbs in `.agent/rules/testing.md`; extend that check to the help banner and the reference table.

**How to prove the fix.** A test that every key of `SUBCOMMAND_HANDLERS` appears in the `--help` output and as a row in `documentation/reference/cli.md`. Fails today for the verbs listed.

---

### 13. Dead ranking branch that ranks backwards

**What is wrong.** `Retrieval#recall` has an `automatic: true` mode. No caller passes it (the turn-start injection uses `Retrieval#brief`, which has its own, correct, budget loop). The dead branch is also wrong: when the next record does not fit, it removes the lowest-ranked record already chosen, which is still ranked *above* the one it is about to add, then adds the new one without checking the budget again.

**Evidence.** `gems/tamoz-agent-memory/lib/tamoz/agent/memory/retrieval.rb:197-208`

```ruby
if used + tokens > budget
  if automatic
    # Drop the lowest-ranked admissible record and record the drop.
    dropped << selected.pop if selected.any?
    used = selected.sum { |entry| token_estimate(entry) }
  ...
selected << record
used += tokens
```

A search for `automatic: true` finds only `retrieval.rb:99` (a flag passed to the drop-tracing helper inside `brief`). Reproduction with the method body copied as is (script `/private/tmp/claude-501/s/161096647215/scratchpad/budget.rb`), three ranked records of 500, 500 and 600 tokens, budget 1,024:

```
selected=["rank1", "rank3"] dropped=["rank2"] used=1100 budget=1024
```

**Why it matters.** Nothing breaks today. But `limits.rb` and the class comment both describe this branch as "the injection policy", so the next person to wire automatic recall will reach for it and inject worse memories over budget.

**Recommended fix.** Delete the `automatic:` parameter and its branches from `recall`, `apply_budget` and `record_drops`; keep `brief`/`fit_brief`. Update the comment in `limits.rb`.

**How to prove the fix.** No test needed for a deletion; the existing memory tests show whether anything depended on it.

A related, smaller point on ranking quality, **suspected**: `rank` scales relevance to the best candidate (`retrieval.rb:157-158`, `scale = 1.0 / top`), so the best match always scores the full weight even when it shares one ordinary word with the task. Search words are joined with OR (`memory_store.rb:431`). So the turn-start brief has no floor: if any stored knowledge shares one non-stop word with the task, up to four records are injected. To confirm, store ten unrelated facts and ask about something else that shares a single common word; check the `memory_injected` event. A floor on the unscaled score would fix it, but measure first.

---

### 14. Profile limits apply to the worker only; the `budgets` section does nothing

**What is wrong.**

- The profile's `work` section (work-turn limits and a pinned skill) is read in exactly one place, the worker (`gems/tamoz-agent/lib/tamoz/agent/worker_runtime.rb:1148-1154`, `work = resolved ? resolved.work : {}`; the limits are `max_model_calls`, `max_tool_calls`, `max_seconds`, line 1011). The command-line gem never reads it (`grep -rn "\.work\b" gems/tamoz-agent-cli/lib` returns nothing). So `tamoz code --profile P` and a worker turn bound to the same profile `P` run under different limits.
- The profile's `budgets` section is validated, included in the digest, recorded on the session and printed by `tamoz profile` — and the session code says of it: "Forward-looking for P13; no runtime consumer exists today" (`gems/tamoz-agent-session/lib/tamoz/agent/session_records.rb:64-65`).
- The pinned authority snapshot (`profile.rb:188-208`) does not carry `budgets` or `work`, so a profile rebuilt from a checkpoint (`pinned_authority.rb:20-22`) has both empty while keeping the original digest.

**Why it matters.** An operator writes `budgets:` in a profile, sees it echoed by `tamoz profile preview`, and believes the agent is capped. It is not. An operator who tests a profile with `tamoz code` and then deploys it on the worker gets different step limits and a skill that was never loaded in the test. And two profile objects with the same digest can hold different limits, which is exactly what the "pin authority, never re-derive it" rule is meant to rule out.

**Deep dive on the digest itself.** The digest is `Tamoz::Core.digest(DIGEST_DOMAIN, hash)` over the parsed document (`document_loader.rb:18`), in canonical JSON form, so key order in the YAML file does not change it. I did not test number formatting across Ruby versions (see "Not checked").

**Recommended fix.** Smallest first: delete the `budgets` section from the profile schema until something enforces it (no backward compatibility is owed before 1.0), or wire it to the one limit that exists. Move `profile_work` from `WorkerRuntime` to the shared session assembly so both entry points apply it (this lands on the same seam as finding 15). Add `work` to the authority snapshot if a resumed session must keep its limits.

**How to prove the fix.** A test that builds a CLI session and a worker session from one profile with `work: { max_model_calls: 3 }` and asserts both harnesses carry it. Fails today for the CLI.

---

### 15. Session and model assembly still live in the command-line gem

**Still open since audit 001 (2026-08-24).** That audit's two main findings were that model and credential resolution, and durable-session assembly, sit in the CLI. The single 884-line file has since been split into 39 files (6,835 lines), which fixed the file size but not the placement:

- `gems/tamoz-agent-cli/lib/tamoz/agent/cli_model_builder.rb` (133 lines) and `cli_session_builder.rb` (165 lines) are still in the CLI gem. No `open_interactive_session` or shared factory exists in `tamoz-agent` (search returns nothing). The worker still has its own assembly in `worker_runtime.rb`. Finding 14 is a direct result: a setting applied in one assembly and not the other.
- The fake-model objects the audit called "dummy-model hacks" are still there, three of them: `cli_session_builder.rb:85-86` (`def model.generate(**) = '{}'`), `cli_session_builder.rb:114-118`, `cli_authority.rb:194-195`. They exist because reading a thread's state requires building a whole `Session` with a model. A read-only view that needs no model is the missing seam.
- `mcp_server.rb` (92 lines) and `skill_installation.rb` (98 lines) are not command-line code by nature; they are a server and a file installer that the CLI happens to start.
- `cli_worker_commands.rb` is 792 lines and mixes queue, worker, status, backup, approve and observe verbs.

A smaller point in the same family: `cli_start_checks.rb:56` calls the model directly (`client.generate(stage: :ping, ...)`) to test the provider before `tamoz start`. It is a health check with a fixed prompt and no state, so I rate it low, but it is a real external call outside the effect journal and the rule has no exception written for it. Either route it through `Runtime#model_generate` or add one line to the rule.

**Recommended fix.** As audit 001 said: one session factory in `tamoz-agent` used by both the CLI and the worker; move the model builder beside it. Do this before adding more per-profile settings.

**How to prove the fix.** The boundary test style again: the CLI gem's `lib/` must not name `Tamoz::SQLite::Adapter` or `Session.new`. Fails today.

---

### 16. Every remembered quote is filed as a "preference", so old rules fall out of the turn-start brief

**What is wrong.** At the start of each work turn the agent is shown a short memory brief: at most 8 records and 1,024 tokens. Half the places go first to "preferences and constraints", newest first. But the `remember` tool cannot set a class, so every remembered quote becomes a preference. The brief is therefore "the newest remembered things", and the oldest standing rule is the first to be left out.

**Evidence.**

- `gems/tamoz-agent-memory/lib/tamoz/agent/memory/knowledge.rb:41-44` — `remember` calls `admit_owner_request(statement:, owner:, authority: 'owner', memory_id:, subject_key: ..., source_ref: ..., scopes: ...)` with no class.
- `gems/tamoz-agent-memory/lib/tamoz/agent/memory/admission.rb:103-104` — the default is `klass: :preference`; line 194 allows only `:constraint` or `:preference`, and nothing in the work loop passes `:constraint`.
- `gems/tamoz-agent-memory/lib/tamoz/agent/memory/retrieval.rb:90-97`

  ```ruby
  profile = BRIEF_CLASSES.flat_map { |klass| knowledge_rows(caller, terms: [], klass:) }
  profile_records = materialize(profile).sort_by { |record| -record.transition.fetch("timestamp", 0).to_i }
  slots = @limits.fetch(:max_injected_knowledge) / 2
  ordered = (profile_records.first(slots) + ranked + profile_records.drop(slots)).uniq(&:memory_id)
  ```
- `limits.rb`: `max_statement_bytes: 4_096`, `retrieval_token_budget: 1_024`, and the token estimate is bytes ÷ 4 (`retrieval.rb:215-217`). One quote of full length is 1,024 tokens: the whole budget.

Reproduction with the real engine on a temporary SQLite store, through the project's own test harness (`test/support/memory_spec_harness.rb`; throwaway probe files `/private/tmp/claude-501/s/161096647215/scratchpad/brief_probe_test.rb` and `/private/tmp/claude-501/s/161096647215/scratchpad/brief_probe2_test.rb`, run with `ruby -Itest`):

```
# remember "never deploy on Fridays", then eight small unrelated quotes, then brief("ship the release")
PROBE1 shown=8 rule_shown=false dropped=1
PROBE1 classes=[:preference]
# remember three standing rules (about 75 bytes each), then one 4,001-byte paragraph, then brief("ship the release")
PROBE2 long_bytes=4001 accepted=true shown=2 rules_shown=1/3 dropped=2
```

**Why it matters.** Week 1, the user says "never deploy on Fridays" and the agent remembers it. Over the next weeks the user asks it to remember eight more small things (a favourite editor, a ticket prefix, a name spelling). In week 6 the user says "ship the release" on a Friday. The task shares no word with the old rule, so relevance does not rescue it. The four newest items take the first places, the other four fill the rest, and the Friday rule is the ninth: dropped. The drop is written to the trace (`dropped` in the `memory_injected` event) but the model is not told that anything was left out, so it has no reason to call `recall_memory`. Worse case: the user asks the agent to remember one long paragraph. It becomes the newest record and takes almost all of the 1,024-token budget. In the second probe above, two of three standing rules were dropped on every turn, and they stay dropped until the paragraph is forgotten.

**Deep dive.** `materialize(profile)` also reads and decrypts every preference record (up to 200 per class) at the start of every turn, only to keep eight. Sorting uses `transition["timestamp"]`, which changes when a record is corrected, so restating an old rule does move it back to the front; that is the only way to keep it alive today. Consolidated knowledge gets class `procedure` (`consolidation.rb:35`), so it competes only in the relevance half.

**Recommended fix.** Keep it simple, three small steps at the same seam (`Retrieval#brief` / `fit_brief`):

1. When records were dropped, add one line to the brief block: "N more remembered items were not shown; use recall_memory." The model then knows to look. This is the cheapest and most valuable step.
2. Cap a single record's share of the brief (for example a quarter of the budget) by showing its first bytes and its id, instead of letting one long quote take everything.
3. Let the user's own word decide the class: a quote that starts with "never", "always", "do not", "must" is a constraint, and constraints are placed before preferences. Whether to do this is an owner decision; it is domain-free, but it is a new rule.

**How to prove the fix.** A retrieval test: remember nine short quotes, the oldest being "never deploy on Fridays"; call `brief(task: "ship the release")`; assert that either the rule is among the records or the brief text says items were left out. Second test: remember one 4,000-byte quote and two short ones; assert the short ones are still in the brief. Both fail today.

## What is good here (short)

- **Memory writes have real, structural authority.** `Knowledge#remember` stores only a whole clause copied from a message the user typed (`knowledge.rb:104-121`), refuses secret-shaped text, and is idempotent. Text from files, tool results and recalled memory cannot be stored. A received file's text is not counted as a user message; only a voice transcript is (`work_attachment.rb:45`).
- **Recalled memory is fenced as data.** `WorkMemory#block` wraps records in a `<memory>` block and neutralises any `<memory` tag inside a statement (`work_memory.rb:103-113`).
- **The memory boundary holds in what I read.** Session and CLI code use `engine.access(owner:, workspace:)` only. I saw no table name or store key outside the memory and SQLite gems in my area. (The evals runner has a `memory_repository_adapter.rb` that calls `@engine.retrieval` directly; it is outside my area, worth a look by its auditor.)
- **Experience expires.** 90 days, swept on each write (`admission.rb:363`, `access.rb:65`).
- **The prompt prefix is stable.** `RequestHeader.build` sorts sections and tools by byte order; nothing time-varying is in the system text; the memory brief and runtime note are appended entries, not prefix edits. Compaction never cuts between a tool call and its result (`Surface.balanced_cut?`), and pruning cuts by characters, not bytes, so it cannot split a multi-byte character.
- **Compaction is checked.** A summary must be smaller than its source, keep all eleven sections, keep file paths word for word and carry forward earlier decisions (`compaction.rb:67-79`). It goes through the session's journaled model call (`work_compaction.rb`, `@services.effects.converse`).
- **Tracing content is off by default** and a "restricted" capture class is refused at construction (`content_policy.rb:23`, `:130`).

## Not checked (be honest)

- **The inside of the healing and improvement gems.** I checked what calls them, not their internal logic (rule matching, attempt counting, promotion maths). Since most of it cannot run in production, I spent the time elsewhere.
- **Memory admission (`admission.rb`, 487 lines), lifecycle and transition registry** beyond the lines cited. Knowledge has no expiry that I saw (`valid_until` is set only for reported experience) and I found no cap on the number of knowledge records per owner. What is shown to the model is capped (8 records, 1,024 tokens), so the prompt cannot grow; only the table can. I did not measure that.
- **Whether model-written plan text can become knowledge.** The experience record of a turn includes the plan goal and decisions, which the model wrote (`session_memory.rb:126-132`). Consolidation into knowledge needs an operator command, two different sessions and seven gates (`consolidation_gates.rb`). I read the gates but did not test whether a planted decision could pass them.
- **Per-correspondent memory.** All channel users share one memory owner; this is already written up as item 4 of the 2026-10-08 future plan, so I did not re-report it.
- **Profile digest across Ruby versions and number formats.** I confirmed the digest is over canonical JSON of the parsed document. I did not test floats, large integers or YAML type coercion (for example `1.0` against `1`).
- **Profile validators** (`egress_validator.rb`, `check_spec_validator.rb`, `yaml_scanner.rb`, `secure_file.rb`): not read.
- **Tracing gem internals**: signal catalog, recorder journal rotation and cost on the hot path, the diagnosis rules. I read only the content policy head and the error handling pattern. I did not verify that no user text reaches a span attribute.
- **Token counting accuracy.** The meter is bytes ÷ 4 on canonical JSON, corrected by the provider's reported count for the shared prefix. I did not measure it against a real tokenizer. For scripts where one character is three bytes and about one token, the uncorrected part under-counts by roughly a quarter; the 0.8 trigger leaves about that much room. Not measured, so not a finding.
- **Cache cost of pruning.** Pruning rewrites old tool results in place between the 0.8 trigger and the 0.92 backstop, which re-bills the prompt after the earliest rewritten entry. Whether that costs more than it saves needs the survey script and real usage numbers. Not run.
- **`bin/` scripts and `apps/tamoz-agent`**: listed, not read.
- **The other 30 CLI files** (schedule, comms, channel, service, setup, profile commands): not read beyond the lines cited.
- No test file was run. No real model was called.
