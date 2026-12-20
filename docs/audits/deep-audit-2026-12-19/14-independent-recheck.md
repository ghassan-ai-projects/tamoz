# Independent re-check of fourteen high findings — 2026-12-19

I did not write the original reports. I read the real code for each claim and tried to break it.
Time was very short (17 minutes). Claims A to E were checked by me. Claims F to J and K to N were checked
at the same time by two parallel helper copies of this checker, under the same rules; their full notes are pasted below unchanged.

## Verdict table

| Claim | Report and finding | Verdict | One-line reason |
|---|---|---|---|
| A | Report 05 #3 — a normal network error on a Telegram poll stops every channel | HOLDS (by reading, not run) | Connection refused, DNS and TLS errors are not in the rescue list; nothing on the way up catches them until the thread's catch-all, which stops every surface and returns exit code 1. |
| B | Report 05 #4 — a reply refused with HTTP 400 or 403 is recorded as "unknown" | HOLDS for "unknown" and "never retried" (by reading); "never reported" NOT CHECKED | Any non-2xx answer to a send other than 401, 409 and 429 becomes "send may or may not have happened"; the drainer stores "unknown"; only an operator command changes that row. |
| C | Report 05 #2 — one inbound message over 8,192 bytes blocks the batch forever | HOLDS BUT WEAKER | The mechanism is real and no truncation exists. But Telegram caps a message at 4,096 characters, so only text in 3-byte scripts (Chinese, Japanese, Korean, Hindi, Thai) longer than about 2,730 characters can reach it. English, Arabic and Russian text cannot. Ran the real normalizer to confirm. |
| D | Report 03 #1 — a child graph that pauses fails its parent under `call_many` | HOLDS (by reading, not run) | Each child runs in a bare new thread; the pause is a `throw` that has no matching `catch` in that thread. |
| E | Report 03 #3 — a non-StandardError from a node leaves no failure record and cancels the shared stop token | HOLDS for the stop token (ran); "no failure record" NOT CHECKED | Ran the real thread pool: a `NotImplementedError` in one task cancels the caller's token with reason `pool_worker_failure`. |
| F | Report 01 #1 — reconciled "it did complete" stores no result | HOLDS | Ran the real journal and dispatcher: the replay returns success with an empty value. |
| G | Report 01 #12 — a late "failed" receipt moves an unsafe effect from "unknown" to "failed" | HOLDS BUT WEAKER | Reproduced, but a late receipt settling an "unknown" effect is the tested design; only the missing flag and the misleading audit mark are real defects. |
| H | Report 02 #3 — approval wait counted against both time limits | HOLDS BUT WEAKER | True for the profile time limit. False for the work-turn limit, which already restarts when an approval is answered. |
| I | Report 06 #2 — the strongest baseline gets the answer key | HOLDS | At the pilot seed the baseline is right on 60 of 60 and a perfect model cannot get "go"; "every case" is slightly too strong. |
| J | Report 06 #3 — the interval is not a real bootstrap, zero width with one family | HOLDS | Reproduced both parts with the real class; two nuances limit the reach. |
| K | Report 08 #2 — options after the verb become task text; `tamoz ask --help` starts a model turn | HOLDS | The option parser stops at the first plain word; `ask` joins the rest into the task; `ask` is not in the help-catching verb list. |
| L | Report 08 #3 — the repair half of self-healing has no production caller; rule list always empty | HOLDS | No caller outside tests; both production sites build an empty rule list. The report is slightly too kind. |
| M | Report 04 #3 — a read-only tool is always allowed whatever the policy says | HOLDS BUT WEAKER | The tier override is real, but policy rules still win, and the approval decision record (ADR-053) lists it as an accepted risk the owner asked for. |
| N | Report 04 #4 — "approve writes for this session" covers every file | HOLDS | The grant key is the first part of the absolute path, so one approval allows every later write in the workspace. |

## Claim A — Report 05 #3 — HOLDS (by reading; not run, because a run would need a network call)

**What I read**
- `gems/tamoz-telegram/lib/tamoz/telegram/client.rb:58`: the rescue list is open timeout, read timeout, connection reset, `ETIMEDOUT` and a bad JSON body. Connection refused (`Errno::ECONNREFUSED`), a DNS failure (`SocketError`), host unreachable and a TLS error (`OpenSSL::SSL::SSLError`) are not in it. None of them is a subclass of the listed ones.
- `gems/tamoz-telegram/lib/tamoz/telegram/transport.rb:38-48`: `poll` only rescues "response too large".
- `gems/tamoz-comms-gateway/lib/tamoz/comms/gateway.rb:163-167`: `poll_batch` only rescues the typed transient error.
- `gateway.rb:150-158`: `serve_once` only rescues comms errors. A raw socket error is not one.
- `gateway.rb:106`: `serve_loop` only rescues the poller conflict.
- `gems/tamoz-agent-cli/lib/tamoz/agent/cli_comms_loops.rb:54-55` and `69-73`: the thread's catch-all records the failure and calls `stop_loops(surfaces)`, which stops every surface, not only the failing one. Line 79 then returns exit code 1.
- `gems/tamoz-agent-cli/lib/tamoz/agent/cli_child_processes.rb:56-60`: when one child exits, `tamoz start` stops the other children and returns 1.
- The same gap applies to the first `getMe` call (`gateway.rb:121`, `transport.rb:29`).

**Verdict:** HOLDS. I found no guard. No correction needed.

## Claim B — Report 05 #4 — HOLDS for "recorded as unknown, never retried" (by reading); "never reported" NOT CHECKED

**What I read**
- `client.rb:121-128`: for a send, only 2xx, 429, 401 and 409 have their own branch. A 400 or 403 falls to `refused`.
- `client.rb:132-136`: for a send (`idempotent` false) the error text is not even read; it goes to `transport_failure`.
- `client.rb:192-197`: for a send this builds "send may or may not have happened".
- `client.rb:157`: the same mapping is used when Telegram answers 200 with `ok: false`.
- `gems/tamoz-comms-gateway/lib/tamoz/comms/delivery_drainer.rb:150-158` and `115-117`: that error becomes status "unknown" with no receipt.

- `gems/tamoz-sqlite/lib/tamoz/sqlite/comms_outbox.rb:168-181`: an "unknown" row is only ever changed by the operator's resolve command. The comment says it is "never retried blindly". So "never retried" holds, and it is by design for a real timeout.
- `comms_outbox.rb:22-45`: while a part of a reply is "unknown", later parts of the same request are not sent. So a plain refusal (for example a 403 because the person blocked the bot) also holds back the rest of that reply until an operator resolves it. The report may want to add this.

**Verdict:** the core claim holds: a clear refusal is stored as "maybe sent" and is not retried. "Never reported" is NOT CHECKED: an operator resolve command exists, so an operator who looks can see the row, but I did not have time to search for anything that tells a person on its own.

## Claim C — Report 05 #2 — HOLDS BUT WEAKER

**What I read**
- `gems/tamoz-telegram/lib/tamoz/telegram/normalizer.rb:69-71`: the message text is passed through as is. There is no truncation and no size check in the normalizer.
- `gems/tamoz-comms/lib/tamoz/comms/inbound_envelope.rb:29` and `94`: text over 8,192 bytes raises a validation error when the envelope is built.
- `gems/tamoz-comms/lib/tamoz/comms/errors.rb:8-15`: the validation error is a comms error.
- `transport.rb:43`: the envelope is built for every update inside `poll`, so one bad update fails the whole batch.
- `gateway.rb:157-158`: the error becomes "transient"; line 145 (save the read position) is never reached. The next pass asks Telegram for the same batch again.

**What weakens it**
Telegram itself limits one message to 4,096 characters (and a caption to 1,024). So the text can only pass 8,192 bytes when most characters take 3 bytes: Chinese, Japanese, Korean, Hindi, Thai and similar, in a message longer than about 2,730 characters. English, Arabic, Hebrew and Russian text tops out at 4,096 to 8,192 bytes and is accepted. The 4,096 limit is Telegram's public rule, not something in this repo.

**What I ran** (the real normalizer and envelope, no network)
```
ascii 4096 chars (4096 bytes): ok kind=text
arabic 4096 chars (8192 bytes): ok kind=text
chinese 2730 chars (8190 bytes): ok kind=text
chinese 2731 chars (8193 bytes): Tamoz::Comms::ValidationError: text must be a bounded string comms_error=true transient=false
chinese 4096 chars (12288 bytes): Tamoz::Comms::ValidationError: text must be a bounded string comms_error=true transient=false
```
So the error is a comms error that is not the typed transient one: `poll_batch` lets it through and `serve_once` turns it into "transient" without saving the read position.

**Correction the report needs:** wherever it says a message "over 8,192 bytes" blocks the channel, add: "Telegram caps a message at 4,096 characters, so this needs a long message (about 2,730 characters or more) in a 3-byte script such as Chinese, Japanese, Korean, Hindi or Thai."

## Claim D — Report 03 #1 — HOLDS (by reading; not run)

**What I read**
- `gems/tamoz-graph/lib/tamoz/graph/subgraph_runtime.rb:28-39`: `call_many` starts one plain thread per input and re-raises the first failure through `thread.value`.
- `subgraph_runtime.rb:51-62` and `80-87`: when the child comes back paused, the loop runs again and calls `Tamoz.interrupt` inside that same plain thread.
- `gems/tamoz-concurrency/lib/tamoz/pool/base.rb:43`: the pause is caught with `catch(:tamoz_interrupt)` on the node's own thread. A `throw` cannot cross threads, so in the new thread it becomes an "uncaught throw" error, which `thread.value` raises in the parent node.
- `gems/tamoz-graph/lib/tamoz/graph/interrupt.rb:38`: the pause really is a `throw :tamoz_interrupt`.
- `test/graph_subgraph_fanout_test.rb` is the fan-out test file. A search for "interrupt" and "paus" in it finds nothing, so no test covers a pausing child under `call_many`.

**Verdict:** HOLDS on the code path. Not run.

## Claim E — Report 03 #3 — HOLDS for the stop token (ran); the "no failure record" half NOT CHECKED

**What I read**
- `gems/tamoz-concurrency/lib/tamoz/pool/base.rb:40-50`: `execute` rescues `StandardError` only. `NotImplementedError` is a `ScriptError`, so it escapes.
- `gems/tamoz-concurrency/lib/tamoz/pool/thread_run.rb:7-10` and `61-63`: the worker thread's catch-all records "fatal" and cancels `@token`, which is the token the pool was built with, not a private copy.
- `gems/tamoz-agent/lib/tamoz/agent/worker.rb:235-241`: the worker builds the pool with its own `@cancellation`, and uses the thread pool when concurrency is above 1.

**What I ran** (the real pool, two items, the first raises `NotImplementedError`)
```
threads: map raised NotImplementedError: boom
threads: caller token cancelled=true reason="pool_worker_failure"
inline: map raised NotImplementedError: boom
inline: caller token cancelled=false reason=nil
```
So with the thread pool the caller's own stop token is cancelled, and the error is raised out of `map` in both pools.

**Not checked:** the "leaves no failure record" half. I did not follow what the worker does after `map` raises.


## Claims F to N — checked by the two parallel helpers

These notes are the helpers' own hand-back, shortened. I did not re-run their scripts myself. Their scratch files were deleted at the end, so the outputs below are as they reported them.

## Claim F — Report 01 #1 — HOLDS

**Read**
- `gems/tamoz-sqlite/lib/tamoz/sqlite/effect_reconciler.rb:61-84`: the "completed" branch sets the attempt and the head to `succeeded` and writes no result.
- `gems/tamoz-agent-kernel/lib/tamoz/agent/effect_dispatcher.rb:79-95` and `280-283`: the first pass returns the reconciler's own value; a later pass returns the stored result, and a missing result raises no error.
- `gems/tamoz-agent-session/lib/tamoz/agent/session_effects.rb:255-265`: the real caller does build a receipt, so a real value is dropped.
- `test/agent_session_effect_test.rb:27-47`: the test reconciles once and never replays.

**Ran** (real journal, real SQLite file in a temp folder): prepare and start a reconcilable effect, expire it, reconcile as "completed" with a receipt, then prepare again from a third writer.
```
reconcile: action=return recovered={"output"=>"Applied a.txt"}
replay: action=return head=succeeded attempt_status=succeeded result=nil
replay outcome: status=succeeded value=nil reused=true
```
**Reach:** needs a second crash or lease loss after the reconciliation and before the next checkpoint. The report says this. No correction needed.

## Claim G — Report 01 #12 — HOLDS BUT WEAKER

**Read**
- `gems/tamoz-sqlite/lib/tamoz/sqlite/effect_completion.rb:53-178`: `complete` never checks the lease. Line 91 accepts an attempt in `unknown`; lines 142-151 overwrite the head; line 175 writes `late: false`.
- `test/sqlite_effect_journal_test.rb:225-278` and `:154`: tests pin that an old owner's late "succeeded" receipt moves an unsafe `unknown` head to `succeeded`, and that completion has no lease check on purpose.
- The effect journal decision record (ADR-016) only promises that a late receipt does not overwrite a succeeded head.

**Ran**
```
new owner prepare: action=unknown head=unknown
late complete(failed) by old owner while new owner holds lease: head=failed flag=false attempt=failed
audit rows: prepare | start | complete.failed {"late":false}
```
**Overstated:** the report frames leaving `unknown` without a person as breaking the decided rule. The repo already tests the same path for a late success. The real defects are narrower: no "needs reconciliation" flag, and an audit row that says `late: false`.

**Sentence to change:** "If the owner would rather let a late receipt settle an unknown effect, that is a change to the decided rule and the decision record must be updated in the same change." A late receipt settling an unknown effect is already tested behaviour. The open question is only whether a late *failed* receipt should do so silently. The quoted comment at `session.rb:410-411` is an inaccurate comment, not the rule.

## Claim H — Report 02 #3 — HOLDS BUT WEAKER

**Profile time limit: holds (by reading).** `gems/tamoz-agent/lib/tamoz/agent/worker_runtime.rb:354-358` stamps `opened_at` once; `worker.rb:533` is the only caller; `worker_runtime.rb:426-442` computes "now minus opened_at" with nothing subtracted for waiting; `worker.rb:485-497` and `694-702` check the budget right after the answer arrives.

**Work-turn limit: wrong.** `gems/tamoz-agent-session/lib/tamoz/agent/work_gate.rb:200-210`: after the approval returns, the code writes a fresh `work_started_ms` on both the granted and the denied path. So the work-turn clock restarts when the person answers. `work_research.rb:85` does the same for the research plan checkpoint. No test pins this restart.

**Sentences to change**
- "Both time limits start a clock when the turn starts and never pause it." Only the profile limit does.
- "With the work-turn default of 1800 seconds the same happens after a 30-minute wait: the tool runs, and the next step hands off with `time_budget`." Delete; it does not happen.
- "For the work turn, have the node that handles the resumed approval write a fresh `work_started_ms`." Already done.

**Not checked:** whether a clarification question (not an approval) restarts the work-turn clock.

## Claim I — Report 06 #2 — HOLDS

**Read:** `gems/tamoz-evals-runner/lib/tamoz/evals/benchmark/baselines.rb:35-44, 122-125`; `test/support/benchmark_families.rb:49-59`; `report.rb:118-160, 200-206`; `documentation/benchmark/BENCHMARK_PROTOCOL.json` and the two domain fixtures carry the same numbers on both sides; `test/benchmark_protocol_test.rb:100-149` binds the baseline threshold to the truth threshold on purpose.

**Ran**
```
pilot default (seed 11, 30 per family): fixed_threshold right on 60/60
a perfect candidate vs that baseline: mean_difference=0.0 ci_low=0.0 ci_high=0.0 meets_minimum_effect=false
2000 seeds x 2 families: 66 of 4000 draws were not perfect
```
**Small correction:** "So it is right on every case." It is right on every case at the pilot seed and in about 98 of 100 seed draws. This does not rescue "go". The holdout seed and the real-provider path were not run.

## Claim J — Report 06 #3 — HOLDS

**Read:** `comparison.rb:26-42` keeps each case once even when its family is drawn twice; `:70-73` turns a missing family into one cluster; `:53`; no verdict checks the number of clusters.

**Ran**
```
one family, 6 cells: mean_difference=0.5 ci_low=0.5 ci_high=0.5 meets_minimum_effect=true clusters=1
two equal families: repo ci=[0.0, 1.0]  true bootstrap ci=[0.0, 1.0]
five families: repo ci=[0.0, 0.667]  true bootstrap ci=[0.0, 0.8]
```
**Nuance:** with the two equal families in the protocol the result equals a true bootstrap. Zero width with one family would be true of any family-level bootstrap; the real gap is that the verdict does not refuse to decide with one family. Suggested addition after "The interval has zero width.": "This would be true of any family-level bootstrap; the defect is that the verdict does not refuse to decide with one family."

## Claim K — Report 08 #2 — HOLDS

**Read:** `gems/tamoz-agent-cli/lib/tamoz/agent/cli_argument_parser.rb:27` (`order!` stops at the first plain word); `cli_session_commands.rb:29-30, 428-432` (`ask` joins the rest into the task); `cli.rb:97-100` (the help-catching verb list has no `ask`, `code`, `investigate`, `deep-research`).

**Ran** (real parser, then the real command-line class with a stand-in model factory that only records the call; no model, no network)
```
["ask","fix","it","--allow-changes"] => rest=["fix","it","--allow-changes"] allow_changes=false
["--allow-changes","ask","fix","it"] => rest=["fix","it"] allow_changes=true
["ask","--help"]  => rest=["--help"] help_printed=false
CLI ["ask","--help"]: factory_called=1   (a model was about to be built for the task "--help")
CLI ["code","fix","it","--allow-changes"]: status=64 factory_called=0
```
**Weakeners:** a trailing flag fails safe (less permission, never more). **Correction:** "Both fail today (the model factory is called)." is true for `ask --help` only; `code fix --allow-changes` already exits 64, without a hint about flag position.

## Claim L — Report 08 #3 — HOLDS (report slightly too kind)

**Read:** `gems/tamoz-agent/lib/tamoz/agent/self_healing_coordinator.rb:35` is named only in its own file across `gems/*/lib`, `exe`, `script`, `Rakefile`. `worker.rb:64` and `agent.rb:59` are the only places a rule list is made, both empty defaults. The real callers (`cli_worker_commands.rb:269-275`, `cli_one_shot.rb:17-21`) pass no rules. `rule_registry.rb:31-35` loads nothing. `docs/memory-learning-healing-wiring-2026-10-08/FUTURE_PLAN.md:30` already states this as a known deferred state.

**Ran**
```
fresh registry rule_ids=[]
assess_crash / assess_tool_failure / assess_turn(failed) => route "escalated", rule_id nil
Classification.classify calls=0
```
**Correction:** "Verdict in plain words: **partly wired** — classification is wired, remediation is an orphan." The gem's classifier is never reached either; only the failure record and a category table inside the agent gem run.

## Claim M — Report 04 #3 — HOLDS BUT WEAKER

**Read:** `gems/tamoz-approval/lib/tamoz/approval/policy_document.rb:60-82` (a classified tool marked read-only gets the "read" tier; an unclassified tool does not); `evaluator.rb:15-25` (deny rules, then ask/allow rules, then the tier default — the override touches only the last step); `mcp_source_builder.rb:246-248` (the mark comes from the operator's list, not the server); `policy/base.yaml:36-49` comments state the behaviour; `documentation/adr/adr-053-approval-gem.md:30-35, 63, 68-71, 76-80` lists it as residual risk, owner-requested 2026-10-08; `test/approval_engine_test.rb:102-130` pins it.

**Ran** (real engine, bundled policy)
```
mcp:websearch/search read_only            => allow tier=read
mcp:mail/send_email  read_only            => allow tier=read
mcp:files/read read_only target=.env      => deny rule=credential-files
totally_unknown_tool read_only            => ask  tier=local_execute
policy copy with one added ask rule       => ask  rule=ask-search
```
**Overstated:** "always allowed, whatever the policy file says" is false: a deny or ask rule still applies. It is an accepted, recorded decision. The real remaining gap is that the policy self-tests cannot carry an effect class.

**Sentences to change:** "First, the record is not true: the YAML and its self-test say "ask", the running system says "allow"." Only the self-test shows "ask"; the YAML comment and ADR-053 state the real behaviour.

## Claim N — Report 04 #4 — HOLDS

**Read:** `evaluator.rb:132-143` (key uses the first path part); `engine.rb:37` and `target_path.rb:9-18` (every target is made absolute first); `policy/base.yaml:83-88` (the stated intent is one top-level folder); `cli_session_builder.rb:139` (`review`, where writes ask, is the default profile for durable command-line sessions); `gems/tamoz-tools/lib/tamoz/tools/path_resolver.rb:104-110` (write tools refuse paths outside the workspace, so the reach is "every file in the workspace").

**Ran** (real engine, `review` profile, temp folder as workspace)
```
apply_patch docs/notes.md       => ask  key target_root=["private"]   (approved for the session)
apply_patch ci/workflows/ci.yml => allow rule=engine.grant_hit
create_file test/evil_test.rb   => allow rule=engine.grant_hit
apply_patch Gemfile             => allow rule=engine.grant_hit
same file, another session      => ask
```
**Correction:** "This only bites in the profiles that ask for writes (`review`, `unattended`); `base` and `auto` allow writes anyway." Add that `review` is the default for durable command-line sessions.
