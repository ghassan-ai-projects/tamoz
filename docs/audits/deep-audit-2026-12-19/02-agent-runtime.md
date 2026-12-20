# Agent runtime — deep audit, 2026-12-19

Area: the session gem (`gems/tamoz-agent-session`), the agent gem (`gems/tamoz-agent`), and the non-effect parts of
the kernel gem (`gems/tamoz-agent-kernel`). Branch `studio-runtime-requests`, head `3480d039`.

All line numbers are from that head. Nothing in the repository was changed except this file.

## What I read (files and how much of each)

| File | How much |
|---|---|
| `gems/tamoz-agent/lib/tamoz/agent/worker.rb` (1446 lines) | The poll loop, work list, claim, stop watcher, recover, resume, settle, budget stop, heartbeat, model-call events: about 55%. Not read: schedule delivery details, healing, notification text. |
| `gems/tamoz-agent/lib/tamoz/agent/worker_runtime.rb` (1358 lines) | Budgets, occurrences, thread and child profile pinning, session building, the new profile skill and limits: about 35%. |
| `gems/tamoz-agent/lib/tamoz/agent/runtime_directory.rb` | The new declared-result loading only. |
| `gems/tamoz-agent-session/lib/tamoz/agent/session_work.rb` (321 lines) | About 80%. |
| `gems/tamoz-agent-session/lib/tamoz/agent/session_effects.rb` | Model call paths (`model_call`, `converse`, `transcribe`, `until_cancelled`): about 35%. |
| `gems/tamoz-agent-session/lib/tamoz/agent/work_delegation.rb`, `subagent_apps.rb`, `work_tools.rb`, `work_gate.rb`, `work_context.rb`, `session.rb` | Only the parts touched by the Agent Studio commit and the subagent run path. |
| `gems/tamoz-cancellation/lib/tamoz/cancellation/stops.rb`, `race.rb` | All. |
| `gems/tamoz-graph/lib/tamoz/graph/subgraph_runtime.rb` | The child call path (to check that a stop reaches a subagent). |
| `gems/tamoz-sqlite/lib/tamoz/sqlite/effect_census.rb` | All (the budget count reads it). |
| `gems/tamoz-harness/lib/tamoz/harness/loop_policy.rb`, `gems/tamoz-agent-profile/.../work_validator.rb` | All. |
| Commit `bad3be1e` (Agent Studio runtime requests) | The full diff for the three runtime gems, the harness loop policy and the profile validator. |
| `docs/STUDIO_REQUESTS_BAR.md`, `docs/STUDIO_REQUESTS_PLAN.md`, the 2026-09-15 functionality audit findings table | Skimmed for what is already known. |

## Summary table

| # | Finding | Severity | Confidence | Effort |
|---|---|---|---|---|
| 1 | The budgets are checked only after the turn has run; a finished answer is then thrown away, and an over-budget thread keeps spending | High | Confirmed by reproduction | M |
| 2 | The model-call count reads only the oldest 10,000 effects of the whole database, so on a busy node the budget silently stops working | High | Confirmed by reproduction | S |
| 3 | Time spent waiting for a person's approval is counted as work time, by both time limits | High | Confirmed by reproduction (profile time limit); by reading (work-turn limit) | S |
| 4 | With `max_seconds: null`, no time limit acts while a turn is running | Medium | Confirmed by reading | S (decision) |
| 5 | One long turn blocks the whole worker pass: new work, approvals, schedules and the heartbeat all wait | Medium | Confirmed by reading | M |
| 6 | A user's stop is only read by the work route; the three other routes never look at it | Medium | Confirmed by reading | S (decision) |
| 7 | Failures on the stop path and the model-call event path are swallowed without a trace | Medium | Confirmed by reading | S |
| 8 | Work-route model calls produce no durable model-call event | Low | Confirmed by reading | S |
| 9 | Four profile budgets are accepted but never enforced, and a stop is reported under the name of one of them (still open since the 2026-09-15 audit) | Low | Confirmed by reading | S |
| 10 | Dead code on the budget-stop path (`stop_text` ignores its view; the view is loaded for nothing) | Low | Confirmed by reading | S |
| 11 | `worker.rb` and `worker_runtime.rb` are two very large classes; the budget code is the cleanest piece to pull out | Low | Confirmed by reading | M |
| 12 | A running worker never re-reads a profile: an edited profile keeps its old authority for old threads, fails every child task, and fails every new thread with a wrong message | High | Confirmed by reproduction (threads); by reading (child tasks) | S |
| 13 | New result code: the "must be the last call" check now exists twice; a declared result that can never be offered is accepted silently | Low | Confirmed by reading | S |

The table is in the order I found things. By importance: 1, 2, 12, 3, 5, then the rest.

The "unfixed model-calls budget bug" noted by an earlier session was this: the count only matched effects named
`model.generate...`, so work-route calls (named `model.converse.work_step`) were never counted. **That exact bug is
fixed** on this branch (`worker_runtime.rb:424`, `MODEL_CALL_OPERATIONS`). Findings 1, 2 and 3 are what is still wrong
with the same budget.

## Findings

### 1. The budgets are checked only after the turn has run

**What is wrong.** The profile's `model_calls` and `wall_clock_seconds` budgets are read in exactly one place: `settle`,
which runs after the whole turn has finished. Nothing checks them before a request is claimed or between model calls.
So a budget never prevents spending. It only relabels a turn that already spent. And because the model-call count
covers the whole life of the thread (not one request), once a thread is over the limit every later request runs a
full turn, pays for it, and has its answer thrown away.

**Evidence.**

`gems/tamoz-agent/lib/tamoz/agent/worker.rb:693-702` — the only caller of `exhausted_budget`:

```ruby
def settle(session, thread_id:, occurrence_id:, request: nil)
  # The budget is checked BEFORE the outcome is interpreted, ...
  spent = exhausted_budget(thread_id)
  if spent
    return budget_exhausted(
      {thread_id:, head_request_id: occurrence_id},
      budget: spent.fetch(:budget), detail: spent.fetch(:detail)
    )
  end
```

`worker.rb:533-536` — the turn runs to its end before `settle`:

```ruby
request = watching_for_stop(thread_id, occurrence_id) do
  session.app.durable_runner.run_next(thread: thread_id, owner_id: owner_id)
end
```

`gems/tamoz-agent/lib/tamoz/agent/worker_runtime.rb:426-430` — the count is per thread, for all time:

```ruby
model_calls = checkpoints.effect_census.count do |row|
  row[:thread_id] == thread_id && row[:operation].to_s.start_with?(*MODEL_CALL_OPERATIONS)
end
```

`worker.rb:425-431` — the stop message is built without the answer (`session` is nil on this path, and
`stop_text` ignores the view anyway, see finding 10).

**Reproduction.** A throwaway test that reuses the repository's own budget test setup
(`test/agent_budget_test.rb`, `with_runtime(budgets: {"model_calls" => 2})`, scripted model). Output:

```
REPRO model requests made under a budget of 2: 4
REPRO events: [..., "request.claimed", "request.stopped/model_calls/budget_exhausted", ...]
REPRO second request model requests: 1
REPRO events after: [... "request.claimed", "request.stopped/model_calls/budget_exhausted", ...]
```

With a limit of 2, the model was called 4 times and the finished answer ("done") was replaced by a stop. A second
request on the same thread was claimed, the model was called again, and that answer was also replaced by a stop.
The existing test `test_a_work_route_turn_counts_against_the_model_call_budget` (`test/agent_budget_test.rb:90`)
passes on this same run; it only asserts the stop event, not how many calls were made.

**Why it matters.** An operator sets `model_calls: 40` to cap cost for an unattended agent. A work turn may make up
to 60 model calls on its own (`LoopPolicy.default`, `gems/tamoz-harness/lib/tamoz/harness/loop_policy.rb:7`). The
turn makes 60 calls, finishes with a good answer, and the user receives "stopped: budget" instead of the answer. From
then on, in a chat thread, every new message costs a full turn (up to 60 more calls each) and always ends as a stop.
The limit that was meant to cap cost now guarantees wasted cost.

**Deep dive.** The comment at `worker.rb:694` shows the intent: report a spent run as a budget stop "rather than
... whatever the turn happened to look like". That was reasonable when a turn was one or two `model.generate` calls
in the planned route. In the work route one turn is a whole agent loop, so "after the turn" is far too late. The
work loop has its own limit (`max_model_calls`, checked every step in `SessionWork#budget_reason`,
`session_work.rb:170-174`), but that one counts steps of this turn only and knows nothing of the profile budget.
So there are two model-call limits that do not know about each other: one acts in time but is per turn, the other is
per thread but acts too late. The comment at `worker.rb:435-440` says "Raising the ceiling and re-queueing is the
deliberate way to continue", which confirms the per-thread-lifetime meaning is intended; the cost of every later
request is the part that was not thought through.

**Recommended fix (least machinery).** Two small changes at existing seams, no new class:

1. Check before spending. In `claim_and_run` (`worker.rb:527`), call `exhausted_budget(thread_id)` before
   `run_next`. If the thread is already over, fail the request as a budget stop without running it.
2. Make the turn respect what is left. `WorkerRuntime#profile_work` (`worker_runtime.rb:1148`) already passes the
   profile's work limits into the turn's loop policy. The session is built per profile, not per thread, so the
   simplest correct rule is a validation rule in the profile: refuse a profile whose `work.max_model_calls` is larger
   than `budgets.model_calls`. Then one turn can never pass the thread budget by more than what earlier turns used,
   and step 1 stops the next turn.
3. Keep the answer. When a turn finished on its own and only crossed the line, deliver its answer and record the
   budget stop for the next request, instead of discarding work that is already paid for. This is an owner decision
   (it changes what "budget stop" reports); say it in the budget's documentation either way.

**How to prove the fix.** Extend `test/agent_budget_test.rb`: (a) queue a second request on a thread already over
budget and assert the scripted model received zero requests for it; (b) assert a profile with
`work.max_model_calls` above `budgets.model_calls` is refused at load. Both fail today (the reproduction above is
case (a)).

### 2. The model-call count reads only the oldest 10,000 effects of the whole database

**What is wrong.** `budget_usage` asks the store for the "effect census" with no arguments, then counts rows for
one thread in Ruby. The census is a list of every effect in the database (all threads), oldest first, cut at 10,000
rows. Once the database holds more than 10,000 effects, the newest rows are the ones cut off. A new thread's model
calls are then not in the list at all, the count is 0, and the budget never fires. Nothing reports this.

**Evidence.**

`gems/tamoz-agent/lib/tamoz/agent/worker_runtime.rb:426-430`:

```ruby
model_calls = checkpoints.effect_census.count do |row|
  row[:thread_id] == thread_id && row[:operation].to_s.start_with?(*MODEL_CALL_OPERATIONS)
end
```

`gems/tamoz-sqlite/lib/tamoz/sqlite/effect_census.rb:22-24` and `:33`:

```sql
FROM tamoz_effects AS e
ORDER BY e.created_at_ms ASC, e.effect_key ASC
LIMIT ?
```

```ruby
def census(limit: 10_000)
```

**Why it matters.** Every model call and every tool call is one effect. A work turn can record up to 60 + 120 of
them. A node that has run a few hundred turns is past 10,000 effects. From that day, every new thread has an
unlimited model-call budget, while old threads still stop. The profile says `model_calls: 40`, `tamoz status` shows
no problem, and an unattended agent in a loop is no longer capped. This is a "fails open" on an authority limit,
which the comments just above (`worker_runtime.rb:408-413`) say must never happen: "a bounded thread into an
unbounded one at the moment ... a ceiling matters most".

**Deep dive.** The census was built for audits and safety counters over the whole journal
(`effect_census.rb:6`). Three runtime paths now use it as a per-thread query:

- `WorkerRuntime#budget_usage` (`worker_runtime.rb:428`) — the budget, on every settle.
- `Worker#emit_durable_model_calls` (`worker.rb:1347`) — the model-call events, on every settle. Same cut: after
  10,000 effects new threads emit no model-call events.
- `gems/tamoz-sqlite/lib/tamoz/sqlite/comms_request_facts.rb:67` and `:71` (outside my area, same pattern).

There is also a cost problem before the correctness problem. The census query runs two correlated sub-queries per
row over the attempts table (`effect_census.rb:13-21`), for up to 10,000 rows, and the worker runs it at least
twice per settled turn, plus a third full scan of the thread's observability journal in
`seed_model_effect_keys` (`worker.rb:1401-1409`). Settle gets slower as the database grows, for every thread.

**Reproduction.** A throwaway test on a temporary test runtime (the repository's own `with_runtime` helper). It ran
one work-route turn (4 model calls), read `budget_usage`, then inserted 10,000 older effect rows for another thread
straight into that temporary database, and read `budget_usage` again:

```
REPRO usage before: 4
REPRO rows in tamoz_effects now: 10007
REPRO usage after 10000 older effects of another thread: 0
```

The thread's four model calls are still in the journal. The budget now sees none of them.

**Recommended fix.** Add one method to the checkpoint store facade (the owning gem, per the gem-boundary rule):
a count of effects for one thread whose operation starts with a given prefix, done in SQL
(`SELECT COUNT(*) FROM tamoz_effects WHERE thread_id = ? AND (operation LIKE 'model.generate%' OR operation LIKE
'model.converse%')`). `budget_usage` calls that. This is less code than today, exact at any size, and uses the
thread index. `emit_durable_model_calls` should take its rows the same way (a per-thread read).

**How to prove the fix.** A store-level test: insert 10,001 effects for thread A, then two model effects for thread
B; assert `budget_usage("B")["model_calls"] == 2`. Today it returns 0 (see the reproduction).

### 3. Time spent waiting for a person's approval is counted as work time

**What is wrong.** Both time limits start a clock when the turn starts and never pause it. If the turn stops to ask
a person for approval and the person answers later than the limit, the turn is ended as "out of time" right after
the approved action has run.

**Evidence.**

Profile wall-clock budget. `worker_runtime.rb:354-358` stamps the start once, at claim:

```ruby
upsert(OPEN_OCCURRENCES, thread_id,
       {"occurrence_id" => occurrence_id, "opened_at" => Time.now.utc.iso8601})
```

`worker_runtime.rb:434-439` measures age from that stamp, and the resume path ends in the same budget check
(`worker.rb:491-496`, `conclude_resolution`):

```ruby
request = watching_for_stop(thread_id, occurrence_id) do
  session.resume(answers, thread: thread_id, request_id: resume_request_id, owner_id: owner_id)
end
...
settle(session, thread_id:, occurrence_id:)
```

Work-turn limit. `session_work.rb:43` stamps `work_started_ms: now_ms` when the turn opens, and
`session_work.rb:170-174` compares against it at every step:

```ruby
seconds = (now_ms - state.fetch(:work_started_ms)) / 1000
work(state).settings.loop_policy.exhausted(model_calls: ..., tool_calls: ..., seconds:)
```

**Why it matters.** The documented example profile sets `wall_clock_seconds: 900` (15 minutes,
`documentation/reference/config.md:99`). The agent asks to run a command at 09:00. The owner taps Approve at 09:20.
The worker resumes the turn, the approved command runs (a real change to the workspace), the turn finishes, and
`settle` then reports `budget_exhausted: wall_clock_seconds` and discards the answer (finding 1). The owner approved
an action and got a "stopped" message; the change was made but the turn that would have verified and reported it is
gone. With the work-turn default of 1800 seconds the same happens after a 30-minute wait: the tool runs, and the
next step hands off with `time_budget`.

`open_occurrence` has exactly one caller, the first claim (`worker.rb:533`), so nothing re-stamps the start.

**Reproduction.** A throwaway test built on the repository's approval test
(`test/agent_decision_flow_test.rb`), with `budgets: {"wall_clock_seconds" => 2}`. The same turn, the same approval,
only the wait before approving differs:

```
REPRO waited 0s before approving:   events=["request.claimed", "request.paused", "request.approved", "request.completed"] file_changed=true
REPRO waited 2.3s before approving: events=["request.claimed", "request.paused", "request.approved", "request.stopped/wall_clock_seconds"] file_changed=true
```

In the slow case the approved edit was applied to the file, and the request was then reported as stopped for time.
(Two unnamed worker lines were removed from each list for width.) The work-turn half (`max_seconds`) was not run.

**Deep dive.** A paused turn keeps its open-occurrence record on purpose (`worker.rb:256-262`: "An open occurrence
wins the thread's slot"), so the age keeps growing while the thread is parked. Neither clock knows about the
pause. The ask already has its own deadline (`enforce_ask_deadlines`, `worker.rb:133`), so the waiting time is
already bounded by a separate, correct mechanism; counting it again in the work budget is double accounting.

**Recommended fix.** Restart both clocks on resume. In `conclude_resolution` (`worker.rb:485`) call
`@runtime.open_occurrence(thread_id, occurrence_id)` before `session.resume` (it is an upsert, so it re-stamps
`opened_at`). For the work turn, have the node that handles the resumed approval write a fresh `work_started_ms`.
That makes each limit mean "time the agent worked since it last had the floor", which is what an operator expects.
If the owner would rather keep total elapsed time as the meaning, then say so in `config.md` and make the approval
prompt show the remaining time.

**How to prove the fix.** A worker test with `budgets: {"wall_clock_seconds" => 1}`: a turn pauses for approval,
the test waits 1.2 seconds (or injects the clock), approves, and asserts `request.completed`. Today it ends as
`request.stopped` with `budget: wall_clock_seconds`.

### 4. With `max_seconds: null`, no time limit acts while a turn is running

**What is wrong.** The Agent Studio change lets a profile set `work.max_seconds: null`, meaning "no per-turn time
limit". The recorded decision was that the profile's `wall_clock_seconds` budget is then "the hard time stop". It is
not a hard stop: it is only read after the turn has returned (finding 1).

**Evidence.** `gems/tamoz-harness/lib/tamoz/harness/loop_policy.rb:46`:

```ruby
'time_budget' if max_seconds && seconds >= max_seconds
```

and `worker.rb:693-697` (the only wall-clock check, after the turn). Even the non-null `max_seconds` is only read
between steps (`session_work.rb:52`), so one stuck tool call or model call is not bounded by it either.

**Why it matters.** A profile with `max_seconds: null` and `wall_clock_seconds: 900` reads as "stop after 15
minutes". In fact the turn runs until its model-call or tool-call counts run out, however long that takes, and is
then relabelled as a time stop.

**Recommended fix.** No new mechanism. Either (a) pass the profile's `wall_clock_seconds` in as the turn's
`max_seconds` when the profile sets `max_seconds: null` (one line in `WorkerRuntime#profile_work`,
`worker_runtime.rb:1148-1154`), so the existing between-steps check enforces it; or (b) refuse `max_seconds: null`
unless the owner accepts an unbounded turn, and say so in `config.md:196`. Option (a) is smaller and matches the
recorded decision.

**How to prove the fix.** A session test with the profile above and a scripted model whose steps each advance an
injected clock: assert the turn hands off with `time_budget` before its model-call limit.

### 5. One long turn blocks the whole worker pass

**What is wrong.** Each poll pass collects a batch of threads and runs them through a pool, and waits for every one
to finish before the pass ends. While one long turn runs, the worker does nothing else: it does not pick up newly
queued requests, does not consume an Approve press for another thread, does not enforce approval deadlines, does
not start due schedules, does not reload the approval policy, and does not write a heartbeat.

**Evidence.** `worker.rb:130-137` (one pass does everything in sequence) and `worker.rb:234-241`:

```ruby
pool = Tamoz::Pool.for(@concurrency > 1 ? :threads : :inline, size: @concurrency, ...)
pool.map(entries) { |entry| advance_thread(entry) }
```

`worker.rb:103-110` — the heartbeat is written only on a pass that found no work:

```ruby
elsif !worked
  reason = "signal" if sleep_until_due == :cancelled
  break if stopping?

  heartbeat
end
```

`documentation/operations/operations.md:48-50` tells supervisors: "a supervisor that sees neither work events nor
heartbeats for several intervals is looking at a hung worker".

**Why it matters.** With `--concurrency 4`, three short chats finish in seconds and one research turn runs for 25
minutes. For those 25 minutes three pool slots sit idle and every new message on any thread waits. A scheduled job
due in that window starts late. An approval deadline that passes in that window is not enforced until the pass
ends. And a supervisor following the documented rule sees no event and no heartbeat for 25 minutes (several times
the 30-second interval) and may restart a healthy worker in the middle of a turn. The new heartbeat was added for
Agent Studio to tell a hung runtime from a live one; as built it cannot tell "hung" from "busy".

**Deep dive.** The loop is batch-and-join: `poll_once` → `advance_pending_threads` → `pool.map` (joins). The
`@concurrency` setting only helps threads that are in the same batch at the same moment. `decision_waiting?`
(`worker.rb:225-232`) and `enforce_ask_deadlines` only run at the top of a pass.

**Recommended fix.** Smallest step first: write the heartbeat from the stop-watcher side as well, or simply at the
top of every pass and from a tiny timer thread while a pass is running, so "alive" does not depend on being idle.
That fixes the supervisor story with a few lines. The head-of-line blocking itself needs a design change (keep a
set of running threads, start new ones when a slot frees). That adds machinery, so per the owner's rule it belongs
in a future plan, not in this fix. Until then, document that `--concurrency` does not help against one long turn.

**How to prove the fix.** A worker test with a scripted model that blocks for longer than `heartbeat_interval`:
assert at least one `worker.heartbeat` event is emitted while the turn is in flight. Fails today.

### 6. A user's stop is only read by the work route

**What is wrong.** The rule is "a user's stop ends the turn; it never aborts the graph" (ADR-057). The stop token is
read in two places only, both on the work route. The session still has three other routes (`legacy`,
`experimental`, `adaptive`). Their model calls and their step loops never look at the stop.

**Evidence.** All readers of the stop registry in the three runtime gems:

```
gems/tamoz-agent-session/lib/tamoz/agent/session_effects.rb:133:  token = Tamoz::Cancellation::Stops.token(context.thread_id)
gems/tamoz-agent-session/lib/tamoz/agent/session_work.rb:113:     def stopped?(context) = Tamoz::Cancellation::Stops.requested?(context.thread_id)
```

`until_cancelled` (`session_effects.rb:132`) wraps `converse` and `transcribe` only. `generated`
(`session_effects.rb:35-42`, operation `model.generate.<stage>`) is not wrapped.
`gems/tamoz-agent-session/lib/tamoz/agent/session.rb:57`: `ROUTINGS = %i[legacy experimental adaptive work].freeze`.

The work route is not the default. `WorkerRuntime.open` defaults to `routing: :legacy`
(`gems/tamoz-agent/lib/tamoz/agent/worker_runtime.rb:45`), and `tamoz worker` only uses the work route when given
`--work-routing` (`gems/tamoz-agent-cli/lib/tamoz/agent/cli_argument_parser.rb:106`). `tamoz start` passes it
(`cli_channel_processes.rb:28`); a hand-started `tamoz worker` does not.

**Why it matters.** On a worker started with another route, `tamoz queue cancel` (new on this branch) is accepted,
the stamp is written, the watcher sets the token, and nothing reads it. The turn runs to its natural end. The
caller was told the cancel was accepted.

**Deep dive.** The ADR text scopes itself to the work loop ("The work loop checks it at its next step"), and its
status line says "Implementation: Complete". That is true only if the work route is the only supported route. The
good part: inside the work route the rule is implemented correctly. `step` and `gate` check the stop
(`session_work.rb:50`, `:60`), a model call in flight is abandoned and journaled as a failed attempt
(`session_effects.rb:131-137`), the check after the call returns `CANCELLED` (`session_work.rb:122`), and the graph
context's own token is never touched. Subagents run on the parent's thread id (`subgraph_runtime.rb:53`), so a stop
reaches them too.

**Recommended fix.** This is a decision more than a patch. Before 1.0, with no backward compatibility owed, the
simplest truthful state is one route. If `legacy`, `experimental` and `adaptive` are no longer the product, delete
them (and their nodes), and the stop rule becomes complete by construction. If they stay, then either add the same
two checks to their loops or make `queue cancel` refuse on those routes. I did not check which commands or evals
still depend on the other routes; that check comes first.

**How to prove the fix.** A worker test per remaining route: stamp a cancel before the turn, run one pass, assert
`request.stopped` with `cancelled_by_user` and zero model requests. Passes on `work`, fails today on the others.

### 7. Failures on the stop path and the model-call event path are swallowed

**What is wrong.** Several `rescue StandardError` blocks turn a failure into "nothing happened" with no event.

**Evidence.**

`worker.rb:568-572`:

```ruby
def stop_requested?(thread_id, occurrence_id)
  @runtime.checkpoints.cancellation_requested?(thread_id:, request_id: occurrence_id)
rescue StandardError
  false
end
```

`worker.rb:614-620` (`observe_cancellation` → `rescue StandardError; nil`), `worker.rb:1358-1360`
(`emit_durable_model_calls` → `rescue StandardError; :dropped`), `worker.rb:1410-1411`
(`seed_model_effect_keys`), `worker.rb:380-382` (durable failure of a request and the user notification, both
inside one `rescue StandardError; nil`).

**Why it matters.** If the cancel lookup fails every time (a locked or damaged database, or a renamed column after
the schema-28 move of the cancel stamp), the watcher polls twice a second, gets `false` each time, and the user's
stop is never seen. No `worker.error` is emitted, so the operator has nothing to look at. The comment says a failed
lookup "reads as 'not yet' and the next poll tries again", which is right for one failure and wrong for a hundred
in a row. The same file already has the right pattern elsewhere: `actionable_entries` (`worker.rb:213-218`) emits
`worker.error` and explains why "a sick store looks exactly like a quiet one" must not happen.

**Recommended fix.** Keep the "try again" behaviour, add the report: in each of these rescues emit `worker.error`
with the reason (once per turn for the watcher, to avoid a flood). At `worker.rb:378-382`, split the two calls so
a failed notification cannot hide a failed durable write. No new mechanism.

**How to prove the fix.** A worker test with a runtime double whose `cancellation_requested?` raises: assert one
`worker.error` event. Fails today.

### 8. Work-route model calls produce no durable model-call event

**What is wrong.** The worker emits a `tamoz.model.call` observability event for each successful model effect, but
only for operations that start with `model.generate.`. Work-route calls are named `model.converse.work_step`. So
the route every `tamoz start` worker uses emits none.

**Evidence.** `worker.rb:1347-1351`:

```ruby
rows = @runtime.checkpoints.effect_census(limit: 10_000).select do |row|
  row.fetch(:thread_id) == thread_id &&
    row.fetch(:status) == :succeeded &&
    row.fetch(:operation).to_s.start_with?("model.generate.")
end
```

The budget count next door was widened to both names in commit `bad3be1e` (`worker_runtime.rb:424`); this filter
was not. The review log in `docs/STUDIO_REQUESTS_BAR.md` (item L7) corrected the plan's wording instead of the code.

**Why it matters.** Token and cost dashboards built on these events show zero model usage for work-route threads.
Also the budget stop path returns before this method is called (`worker.rb:697-702` comes before `:706`), so a
budget-stopped turn emits no model-call events at all — the turn that spent the most is the one missing from the
record. That second part is still open since the functionality audit of 2026-09-15 (its finding CF12-OBS-01).

**Recommended fix.** Use the same `MODEL_CALL_OPERATIONS` list in both places (one constant, one per-thread store
query from finding 2), and call `emit_durable_model_calls` before the budget check in `settle`.

**How to prove the fix.** In `test/agent_budget_test.rb`, after a work-route run, assert the journal holds one
`tamoz.model.call` event per scripted model request. Fails today.

### 9. Four profile budgets are accepted but never enforced

**What is wrong.** A profile may set `cost_usd`, `input_tokens`, `output_tokens` and `steps`. They are validated,
pinned in the digest, and then ignored. Only `model_calls` and `wall_clock_seconds` do anything. This is written down
as a known limit (`documentation/limitations.md:294-300`), so it is not hidden. Two things are still wrong today:

1. The worker reports a stop under the name `steps` that has nothing to do with the profile's `steps` budget.
2. The reason the limitations page gives ("nothing in the model path reports usage back to the runtime yet") is no
   longer true for the work route, which records provider usage on every step (`session_work.rb:141-145`,
   `turn_usage.rb:9`).

**Evidence.** `gems/tamoz-agent-profile/lib/tamoz/agent/profile.rb:85-87`:

```ruby
BUDGET_KEYS = %w[
  cost_usd input_tokens output_tokens wall_clock_seconds steps model_calls
].freeze
```

`worker.rb:405`: `%w[model_calls wall_clock_seconds].each do |name|`.

`worker.rb:289-294`:

```ruby
rescue Tamoz::RecursionLimitError => error
  # The graph refused to take another super-step because the profile's
  # `steps` budget is spent. ...
  budget_exhausted(entry, budget: "steps", detail: error.message, session:)
```

The graph's step limit comes from the global `Tamoz.configuration.recursion_limit` and the work loop policy
(`gems/tamoz-agent-session/lib/tamoz/agent/session.rb:139-143`). I searched every gem for a reader of the profile's
`steps` value and found none.

**Why it matters.** An operator who writes `cost_usd: 5` believes spending is capped at five dollars. An operator
who sees `request.stopped budget: steps` goes to raise `steps` in the profile, and nothing changes. Still open since
the functionality audit of 2026-09-15 (its finding F25-SEC-02, "inert accepted budgets").

**Recommended fix.** The simple one: remove the four keys from `BUDGET_KEYS`, so a profile that sets them is refused
with a clear message, and add each back the day something enforces it. No compatibility shim is owed before 1.0.
Rename the reported budget at `worker.rb:294` to what it is (the graph step limit) and fix the comment.

**How to prove the fix.** A profile test: a profile with `budgets: {cost_usd: 5}` is refused. Fails today.

### 10. Dead code on the budget-stop path

**Evidence.** `worker.rb:969-971`:

```ruby
def stop_text(_view, reason:, budget: nil)
  ChatReply.stopped(reason, budget:)
end
```

and its caller `worker.rb:426-431`:

```ruby
view = session && view_of(session, thread_id)
notify_sink(thread_id, "request.stopped", stop_text(view, reason: 'budget_exhausted', budget:), ...)
```

The view (a full state load and validation) is computed and then ignored. **Fix:** delete the `view` line and the
`_view` parameter. If finding 1's "keep the answer" option is taken, this is where the view would be used instead.

### 11. Two very large classes

`worker.rb` is 1446 lines and `worker_runtime.rb` is 1358 lines. `Worker` holds the poll loop, schedules, approvals,
stop watching, settlement, budgets, healing, notifications and observability events. `WorkerRuntime` holds storage
records, profile pinning, session building, child tasks, schedules and budgets. The budget code is split across
both (`worker.rb:400-447`, `worker_runtime.rb:405-480`), which is part of why findings 1 to 3 were easy to miss:
no single place shows what a budget counts, when, and from which clock.

**Recommended fix.** Following the project's own "move, then simplify" rule: move the budget read and the budget
stop into one small object owned by the agent gem (usage, limit, check, record), then apply findings 1 to 3 there.
Do not split the rest speculatively.

### 13. Small points in the new declared-result code

Fresh review of the Agent Studio commit (`bad3be1e`) in the session gem. The code is tidy; two small things.

**The same check twice.** The commit added a helper for "a finishing tool must be the last call of its step"
(`gems/tamoz-agent-session/lib/tamoz/agent/work_tools.rb:92-96`):

```ruby
def finishing(state)
  return yield if state.fetch(:work_cursor) == state.fetch(:work_pending).length - 1
```

The method directly below it still carries its own copy (`work_tools.rb:99-102`):

```ruby
def report_findings(state, call)
  unless state.fetch(:work_cursor) == state.fetch(:work_pending).length - 1
    return Outcome.new(text: 'Error: call report_findings alone, as the last call of its step.', update: {})
```

**Fix:** make `report_findings` use `finishing`. One rule, one place.

**A result that can never be returned is accepted without a word.** The result tool is only shown to the model
when the profile admits at least one probe and no tool that changes files
(`gems/tamoz-agent-session/lib/tamoz/agent/work_context.rb:238-240`):

```ruby
return probes if probes.empty? || allowed.intersect?(MUTATING_TOOLS)

probes + [Harness::PromptPack.report_tool] + [settings.result&.tool].compact
```

The reference page does say "a read-only turn with probes" (`documentation/reference/config.md:125`). But a runtime
that declares `harness.result` and serves a profile with change tools, or with no probes, starts cleanly and simply
never produces a result. A caller polling `tamoz result` for the declared document waits for something that cannot
come. **Fix:** when the session is built (`WorkerRuntime#build_session`, `worker_runtime.rb:1110`), raise a clear
error if a result is declared and the profile's tools make it unreachable. That is one condition at a seam that
already raises for a changed skill. **Proof:** a profile test with `apply_patch` allowed and a declared result
expects a refusal; today the session builds.

### 12. A running worker never re-reads a profile

**What is wrong.** The rule is that authority is pinned by digest and never looked up again by id (ADR-063): "a
reloaded profile must match the digest recorded at bind time". For a thread, the worker does not reload. It keeps
every profile it has read in memory for the whole life of the process and compares that old copy with the recorded
digest. The check for a child task does reload from disk. So after a profile file is edited, one worker gives three
different answers.

**Evidence.**

`gems/tamoz-agent/lib/tamoz/agent/worker_runtime.rb:882-886` — cached forever (`@profiles` is only ever assigned at
`:1187` and here):

```ruby
def profile(profile_id)
  return nil if profile_id.nil?

  @monitor.synchronize { @profiles[profile_id] ||= load_profile(profile_id) }
end
```

`worker_runtime.rb:742-745` — the thread check uses the cached copy:

```ruby
def validate_thread_profile(binding, thread_id)
  resolved = profile(binding.fetch("profile"))
  expected = binding.fetch("profile_digest", nil)
  return resolved if expected && resolved && resolved.canonical_digest == expected
```

`worker_runtime.rb:1225-1229` — the child check reads the file again:

```ruby
def child_profile_for(binding)
  profile_id = binding.fetch('parent_profile_id')
  resolved = load_profile(profile_id)
  expected_digest = binding.fetch('profile_digest', nil)
  return resolved if expected_digest && resolved.canonical_digest == expected_digest
```

`worker_runtime.rb:1198` and `:1204` — the child's digest is recorded from the cached copy
(`bound_profile = profile(profile_id)`), then checked against the fresh file.

`worker_runtime.rb:763` — sessions are cached by profile id, not by digest:
`@sessions[profile_id] ||= build_session(profile_id, resolved_profile: resolved)`.

**Why it matters.** A worker has been running for a week. The operator edits `profiles/ops.yaml` to remove a tool
(tightening authority) and does not restart the worker.

- Existing threads: the cached old profile still matches the recorded digest, so they keep running with the removed
  tool. The edit has no effect and nothing says so. After the next restart the same threads fail closed with
  "authority profile changed after binding". Same data, two behaviours, depending on a restart.
- Delegated child tasks of those threads: every one is recorded with the old digest and then checked against the
  new file, so every one fails with "child authority profile changed after enqueue", although nothing changed
  between enqueue and run.
- New threads: `tamoz queue add --profile ops` runs in a new process, reads the new file and records the new
  digest. The worker compares its old copy and fails every new request with "authority profile changed after
  binding". Nothing changed after binding; the worker is simply stale. The only cure is a restart, and no message
  says so.

**Deep dive.** Pinning itself is sound: a thread never silently moves to a different profile. The defect is that
"what the worker holds" and "what is on disk" are allowed to differ, and the two validation paths disagree about
which one is the truth. The same in-memory staleness is safe for the pinned skill (the skill snapshot is used for
both the digest check and the text), which is why I do not flag that one.

**Reproduction.** A throwaway test with two `WorkerRuntime` objects on one temporary runtime directory. "Worker A"
is opened before the profile file is rewritten (a `budgets` section is added, which changes the digest). "Worker B"
is opened after.

```
REPRO worker A, thread t1, before edit: ok (Tamoz::Agent::Session)
REPRO worker A, thread t1, after profile edit: ok (Tamoz::Agent::Session)
REPRO worker A budgets for t1 after edit: {}
REPRO fresh worker B, thread t1, after profile edit: raised Tamoz::Core::ToolPolicyError: thread "t1" authority profile changed after binding
REPRO fresh worker B, new thread t2: ok (Tamoz::Agent::Session)
REPRO old worker A, new thread t2: raised Tamoz::Core::ToolPolicyError: thread "t2" authority profile changed after binding
```

So for the same thread and the same file, the old worker says "fine" and a fresh one says "refused". The old
worker also does not see the new budget (`{}`), and it refuses a thread that was bound correctly a moment ago.
The child-task half (every child fails after an edit) was not run; it follows from `child_profile_for` reading the
file while the child's digest is recorded from the cache.

**Recommended fix.** Less machinery, not more: delete the `@profiles` cache and make `profile(id)` call
`load_profile(id)` (one small file read and validation per turn). Key the session cache on
`[profile_id, canonical_digest]`. Then both checks really are "reloaded profile must match the recorded digest",
old threads fail closed at their next turn after an edit (what the rule promises), new threads work without a
restart, and child tasks agree with their parents.

**How to prove the fix.** A runtime-level test on one `WorkerRuntime` instance: bind a thread, call `session_for`
once, rewrite the profile file with one tool removed, call `session_for` again and assert it raises
`ToolPolicyError`. Today the second call returns the cached session. A second case: after the edit, bind a new
thread from a second `WorkerRuntime` on the same directory and assert the first instance can serve it.

## What is good here (short)

- **The stop rule on the work route is right.** The stop lives outside the graph context
  (`gems/tamoz-cancellation/lib/tamoz/cancellation/stops.rb`), the registry is mutex-guarded and removes only its own
  token (`stops.rb:16`), the in-flight model call is abandoned and journaled as a failed attempt, and the graph is
  never aborted. Subagents share the parent's thread id, so the stop reaches them.
- **Authority pinning fails closed.** `validate_thread_profile` (`worker_runtime.rb:742-749`) and
  `child_profile_for` (`worker_runtime.rb:1225-1232`) both raise when the recorded digest is missing or different
  (finding 12 is about which copy of the profile they compare, not about the check itself). The new pinned
  skill (`pinned_skill`, `worker_runtime.rb:1156-1164`) follows the same shape, and the skill text is rendered from
  the same in-memory snapshot the digest was checked against, so it cannot change between check and use.
- **Every model call I found goes through the effect journal.** `generated`, `converse` and `transcribe` in
  `session_effects.rb` all call `EffectDispatcher.run` with the identity keyed on the request.
- **Budgets fail closed on a sick store.** `thread_budgets` and `budget_usage` raise `StoreUnavailableError` rather
  than returning "no budget" (`worker_runtime.rb:408-420`, `:613-619`).
- **Subagents do not inherit the declared result or the pinned skill** (`subagent_apps.rb:84`), which the Studio
  review caught and fixed.
- **The episode path checks its budget before each call.** `ReceiptBudgetController#check_model_call_count!`
  (`gems/tamoz-agent-kernel/lib/tamoz/agent/receipt_budget_controller.rb:111-119`) refuses the call that would pass
  the limit. The worker's profile budget (finding 1) should work the same way.
- Shared worker state (`@parked`, `@processed`, the model-effect key set, the session cache) is guarded by a mutex
  or monitor everywhere I looked.

## Not checked (be honest)

- `gems/tamoz-agent-kernel`: I did not read the work-loop-adjacent kernel files (`receipt_budget_controller.rb`,
  `episode_nodes.rb`, `deliberation.rb`, `request_route.rb`). The episode budget controller has its own
  `model_calls_used` counter that I did not audit.
- `gems/tamoz-agent/lib/tamoz/agent/runtime.rb` (the one-shot runtime, 796 lines) and its `model_generate` path.
- The planned, adaptive and legacy routes in the session gem (`session_adaptive.rb`, `session_steps.rb`,
  `session_planning_context.rb`, `session_records.rb`) beyond confirming they never read the stop.
- State-machine completeness of the session graph (unreachable or missing transitions): not checked.
- Finding 3: the profile time limit was reproduced; the work-turn `max_seconds` half rests on reading.
- Finding 6: I did not check which commands, tests or evals still use the three older routes.
- The new command-line code for Agent Studio (`cli_request_commands.rb`) and the SQLite change feed belong to other
  auditors' areas; I read only what the worker calls.
- Thread safety of `Thread.current[:tamoz_agent_child_delegation_context]` (`worker_runtime.rb:795-808`) under the
  thread pool was not analysed.
