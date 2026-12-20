# Durability and the effect journal — deep audit, 2026-12-19

Scope: the SQLite storage gem (`gems/tamoz-sqlite`) and the effect path in the agent kernel
(`gems/tamoz-agent-kernel/lib/tamoz/agent/effect_dispatcher.rb`) with its callers in the session gem.

"Effect journal" here means the durable record of every outside call: one row per call (the "head"),
one row per try (the "attempt"), and an audit trail of state changes (the "transitions").
A "receipt" is the stored result of a finished attempt. A "lease" is the time-limited right of one
worker to write for one conversation thread; its "fence" is a counter that goes up each time the lease
changes hands, so an old owner can be told apart from the new one.

## What I read (files and how much of each)

Read in full:

- `gems/tamoz-sqlite/lib/tamoz/sqlite/database_kernel.rb`, `connection_pool.rb`, `transaction.rb`,
  `database_file.rb`, `limits.rb`, `error.rb`, `exception_mapper.rb`, `migrator.rb`
- `lease.rb`, `lease_operations.rb`
- `effect_journal.rb`, `effect_preparation.rb`, `effect_lifecycle.rb`, `effect_completion.rb`,
  `effect_reconciler.rb`, `effect_attempt_ledger.rb`, `effect_journal_key.rb`, `effect_record_reader.rb`,
  `effect_transition_log.rb`, `effect_census.rb`
- `checkpoint_pruner.rb`, `checkpoint_committer.rb`, `request_inbox_claimer.rb`
- `gems/tamoz-agent-kernel/lib/tamoz/agent/effect_dispatcher.rb`

Read in part:

- `gems/tamoz-sqlite/migrations/0028.sql` (the three effect tables and the index list)
- `checkpoint_store.rb` (the `open_writer` path), `adapter.rb` (transaction and read wrappers),
  `thread_purge.rb`, `request_inbox_transitions.rb`, `comms_outbox.rb` (claim and reconcile parts)
- `gems/tamoz-agent-session/lib/tamoz/agent/session_effects.rb` (model calls, tool dispatch, the file reconciler)
- `gems/tamoz-agent/lib/tamoz/agent/runtime/effects_journal.rb` (the in-memory journal, first 120 lines)
- `gems/tamoz-agent/lib/tamoz/agent/worker.rb` and `worker_runtime.rb` (only the budget and census callers),
  `gems/tamoz-agent-cli/lib/tamoz/agent/cli_worker_commands.rb` (only `build_status`)
- `test/sqlite_effect_journal_test.rb` (setup and the first tests)
- Earlier audit: `docs/audits/functionality-audit-2026-09-15/analyses/F07-sqlite.md` and `FINDINGS.md`
- `documentation/adr/adr-016-every-external-effect-is-journaled-and-ambiguity-stops-as-unknown.md`
  (rules and threat table), `documentation/architecture/invariants.md` (searched)

I ran seven small throwaway tests against a temporary database to confirm findings 1, 2, 3, 4, 6, 7 and 12,
one small timing script against the SQLite library to confirm finding 11, and one query-plan script
for finding 13.
They live outside the repo, in `/private/tmp/claude-501/s/161096647215/scratchpad/` (a temporary
folder that may be cleared). Each finding below describes its test fully enough to rebuild it.

## Summary table

| # | Title | Severity | Confidence | Effort |
|---|---|---|---|---|
| 1 | A reconciled "it did complete" verdict stores no result, so a replay returns an empty value | High | Confirmed by reproduction | S |
| 2 | Reconciliation does not check which thread the effect belongs to; a writer for thread B can close thread A's effect | High | Confirmed by reproduction | S |
| 3 | Recording the same receipt twice fails when the result has any non-ASCII character | Medium | Confirmed by reproduction | S |
| 4 | One "database busy" moment in the lease renewal thread ends the lease for good; other errors kill the thread silently | Medium | Confirmed by reproduction (busy case); by reading (silent case) | S |
| 5 | The eight-row claim window still starves a queued resume | Medium (was "major") | Confirmed by reading; still open since functionality-audit-2026-09-15 | S |
| 6 | The decided rule "no effect gets more than three attempts" is only enforced on one branch; a repeat-safe effect gets unlimited attempts | High | Confirmed by reproduction | S |
| 7 | The effect census only sees the 10,000 oldest effects in the database; the model-call budget, the "drained" status and model-call reporting all read it, and effect rows are never pruned | High | Confirmed by reproduction (census); by reading (budget, status) | S for the census, M for pruning |
| 8 | Every journal step re-reads and re-verifies all attempts outside the transaction that just changed them | Low | Confirmed by reading | S |
| 9 | An unexpected error from the real call leaves the attempt "running"; the same worker is then told "another owner still holds effect" | Low | Confirmed by reading (path); suspected (how often) | S |
| 10 | `checkout_timeout` is a setting nothing uses | Low | Confirmed by reading | S |
| 11 | While one thread waits on a busy database, every other Ruby thread in the process is frozen | Medium | Confirmed by reproduction | S |
| 12 | A late "failed" receipt from an old owner moves an unsafe effect out of "unknown" with no flag, although the decided rule says only a human can | High | Confirmed by reproduction | S |
| 13 | Nothing in production calls the checkpoint pruner, so no table shrinks on a live thread; when it is called it scans two whole tables per checkpoint; one index is a duplicate | Medium | Confirmed by search (no caller) and by query plan | S for the indexes; the retention rule is an owner decision |

Suggested order if only a few are fixed: 7 (a spending ceiling that silently stops working), 6 and 12
(two places where the code is looser than the decided effect journal rule), 1 (a replay with no
receipt), 2 (the missing thread check). Findings 3, 4, 10 and 11 are each a change of one to three
lines. Finding 13 is mostly an owner decision about how long history is kept.

## Findings

### 1. A reconciled "it did complete" verdict stores no result, so a replay returns an empty value

**What is wrong.** When a worker dies in the middle of a file write, the next worker checks the disk.
If the file is in its expected final state, the effect is marked as succeeded ("reconcile completed").
The dispatcher hands the caller a rebuilt receipt for that one call. But the journal never stores that
receipt. The attempt row is marked `succeeded` with an empty result. If the same effect is replayed
again later, the journal says "succeeded" and returns `nil` as the value.

The same hole exists when a human resolves an effect as succeeded: only the head row changes; the
attempt keeps no result.

**Evidence.**

`gems/tamoz-sqlite/lib/tamoz/sqlite/effect_reconciler.rb:62-71` — the completed branch writes no result:

```ruby
when 'completed'
  tx.execute(
    'effect.reconcile.completed_attempt',
    <<~SQL,
      UPDATE tamoz_effect_attempts
      SET status = 'succeeded', completed_at_ms = ?
```

`gems/tamoz-agent-kernel/lib/tamoz/agent/effect_dispatcher.rb:84-87` — the first time, the value comes
from the reconciler's return, not from the journal:

```ruby
if decision.action == :return
  return recorded_outcome(
    :succeeded, decision.record, key, reconciliation:, value: recovered, reused: true
```

`effect_dispatcher.rb:92-95` — on any later replay, the value comes from the journal, which has nothing:

```ruby
when :return
  attempt = terminal_attempt(decision.record)
  recorded_outcome(
    :succeeded, decision.record, key, reconciliation:, value: attempt&.result, reused: true
```

`gems/tamoz-agent-session/lib/tamoz/agent/session_effects.rb:258-263` — the real caller builds a receipt
that is then thrown away by the journal:

```ruby
EffectDispatcher.reconcile_filesystem(
  toolbox: @configuration.toolbox,
  intent:,
  receipt: { 'output' => reconciled_receipt(intent) }
```

Reproduction (throwaway test, real SQLite journal): prepare and start a `reconcilable` effect, open a
second writer, prepare again (answer: `reconcile`), call `reconcile(disposition: :completed)`, then
prepare a third time. Output:

```
second prepare action=reconcile
reconcile action=return head=succeeded attempt=succeeded result=nil
replay action=return result=nil
```

**Why it matters (failure story).** Worker A starts writing a file and crashes after the write.
Worker B takes over, sees the file is correct, reconciles as completed, and gets the text
"Created notes.md … reconciled: after state proven on disk". Before B saves its next checkpoint, B
also crashes (or loses its lease). Worker C replays the same step. The journal answers "succeeded",
value `nil`. The tool result that goes back to the model is now empty, or the code that unpacks the
tool result fails on `nil`. The effect journal decision (ADR-016) promises that a replay returns the
recorded receipt. Here there is no recorded receipt to return.

**Deep dive.** The journal has two ways to finish an attempt. `complete` stores the result bytes and
their digest (`effect_completion.rb:96-110`). `reconcile` and `resolve` only flip statuses. The
dispatcher hides the gap on the first pass by returning the reconciler's own value (`recovered`).
The gap only shows on the second pass, which needs two failures in a row, so tests that reconcile once
do not see it. `terminal_attempt` (`effect_dispatcher.rb:280-283`) falls back to `attempts.last` when
no attempt has a result, which is why the answer is a quiet `nil` instead of an error.

**Recommended fix.** Let `reconcile` take an optional `result:` and store it on the attempt, with its
digest, in the same `UPDATE` that sets `succeeded`. In `run_reconciliation`
(`effect_dispatcher.rb:151-157`) pass `recovered` through. This reuses the existing `result` and
`result_digest` columns; no schema change. For human `resolve(status: :succeeded)`, do the same with
the evidence the human supplied, or make the dispatcher fail loudly when a succeeded head has no
receipt, rather than returning `nil`.

**How to prove the fix.** A test in `test/sqlite_effect_journal_test.rb`: reconcile as completed with
`result: {"output" => "x"}`, prepare again, and assert the last succeeded attempt's `result` equals
`{"output" => "x"}`. Today the result is `nil`. A second test at dispatcher level: run
`EffectDispatcher.run` three times across two lease changes and assert the third `Outcome#value`
equals the second.

### 2. Reconciliation does not check which thread the effect belongs to

**What is wrong.** `EffectJournal#reconcile` looks the effect up by its key alone. It never compares
the effect's thread and namespace with the thread and namespace of the writer that is calling.
For the "completed" and "unknown" verdicts it also does not validate the lease (that part is by design:
a worker may record what it observed after losing its lease). The result: a writer opened for thread B
can mark an effect of thread A as succeeded.

The earlier audit found exactly this hole in human resolution (their finding "effect resolution accepts
a foreign lease", F07-SEC-01, rated critical). That one is fixed. The same check was not added to
`reconcile`.

**Evidence.**

`gems/tamoz-sqlite/lib/tamoz/sqlite/effect_reconciler.rb:50-57` — reconcile reads the row and checks
only its status:

```ruby
row = EffectJournalRows.effect(tx, effect_key, 'effect.reconcile.row')
raise CheckpointConflictError, 'effect does not exist' unless row

status = row.fetch(9)
unless status == 'reconcile'
```

`effect_reconciler.rb:196-199` — resolve has the scope check that reconcile lacks:

```ruby
if row.fetch(2) != lease.thread_id || row.fetch(3) != lease.namespace
  raise CheckpointConflictError,
        'effect resolution outside the writer row scope'
```

`effect_reconciler.rb:103-110` — the "not applied" branch validates the caller's lease, but it is the
caller's own thread's lease, and it then stamps that foreign fence on the new attempt:

```ruby
EffectAttemptLedger.grant_next!(
  tx, row:, effect_key:, token: candidate_token, execution_id:,
  fence: @guard.lease.fence,
```

Reproduction (throwaway test): an effect on `thread.a` in `reconcile` state; a writer opened on
`thread.b` calls `reconcile(key: <thread A's key>, disposition: :completed)`. Output:

```
thread A second prepare: reconcile
FOREIGN reconcile accepted: action=return head=succeeded thread=thread.a
```

**Why it matters.** Today the only caller, `EffectDispatcher`, builds the key from its own context, so
a normal run cannot hit this. But the journal is the last line of defence for "this effect happened".
Any bug or future caller that passes a wrong key can turn another thread's unfinished file write or
unsafe call into "succeeded" (so it is never retried) or grant a new attempt carrying a fence number
from a different thread. The pinned-authority rule (ADR-063) says such lookups must fail closed.

**What is already accepted, and what is not.** The decision record lists a known leftover risk: a
stale owner *of the same thread* can close an effect as completed after losing its lease
(`adr-016-…md:68`). That is not what this finding is about. The same record promises that a human
resolution is "fenced to the row scope" (`:66`). Reconciliation has no row scope at all, so the
accepted risk is wider in the code than in the record: any writer, for any thread, can do it.

**Deep dive.** The row already carries `thread_id` and `namespace` (columns 2 and 3 of
`EffectJournalRows.effect`). The guard's lease record keeps its thread and namespace even after the
lease has expired, so the scope can be checked without requiring a live lease. That keeps the
"record what you observed after losing the lease" rule intact.

**Recommended fix.** Add the same two-line scope check that `resolve` has, right after the row is read
in `reconcile` (`effect_reconciler.rb:51`). Compare against `@guard.lease.thread_id` and
`@guard.lease.namespace`. No lease validation is added for the completed and unknown branches.

**How to prove the fix.** The reproduction above as a test: assert `CheckpointConflictError` when a
`thread.b` writer reconciles a `thread.a` key. It passes silently today.

### 3. Recording the same receipt twice fails when the result has any non-ASCII character

**What is wrong.** `complete` is meant to be safe to call twice with the same receipt. The check
compares the stored bytes with the new bytes using `==`. SQLite returns stored bytes as binary strings;
the codec produces UTF-8 strings. In Ruby, two strings with different encodings are only equal when
both are plain ASCII. So for any result with an accent, an em dash, a curly quote or an emoji, the
second identical call raises "effect attempt already has a different terminal receipt".

The same trap was already found and fixed in the reader (see the comment at
`effect_record_reader.rb:140-145`). The fix was not applied here.

**Evidence.**

`gems/tamoz-sqlite/lib/tamoz/sqlite/effect_completion.rb:79-87`:

```ruby
if @terminal_attempt_statuses.include?(attempt_status)
  unless attempt_status == status_text &&
         stored_result_bytes == result_bytes &&
         stored_result_digest == result_digest &&
         stored_external_id == external &&
         stored_error_bytes == error_bytes &&
```

`effect_record_reader.rb:144-145` — the reader's fixed version uses `.b` on both sides:

```ruby
raise CheckpointCorruptionError, "#{domain} payload is not canonical" unless
  codec.dump(value).b == bytes.b
```

Reproduction: prepare, start, then `complete` twice with `result: {"reply" => "résumé — ✅"}`.
The ASCII twin of the test passes. The non-ASCII one fails:

```
Tamoz::CheckpointConflictError: effect attempt already has a different terminal receipt
    gems/tamoz-sqlite/lib/tamoz/sqlite/effect_completion.rb:86:in `block in complete'
```

**Why it matters.** Real model replies are almost never pure ASCII. Any path that repeats a completion
(a caller retry after a timeout whose commit did land, or a late duplicate from an old owner) turns a
harmless repeat into a conflict error. The existing test
`test_prepare_start_complete_is_idempotent_and_succeeded_is_immutable` only uses `{"receipt" => "ok"}`,
so it cannot see this.

**Deep dive.** The error payload has the same problem (`stored_error_bytes == error_bytes`); error
messages from providers often carry non-ASCII text. The digests are compared on the next line and are
computed from the same bytes, so the byte comparison adds nothing.

**Recommended fix.** Delete the two byte comparisons and keep the two digest comparisons. That is less
code and removes the encoding trap. (If the owner prefers to keep them, add `.b` on both sides, as the
reader does.)

**How to prove the fix.** Change the existing idempotency test to use a non-ASCII receipt, or add the
reproduction above. It fails today.

### 4. One "database busy" moment in the lease renewal thread ends the lease for good

**What is wrong.** Each open writer has a background thread that renews its lease every third of the
lease time. If one renewal hits a busy database (after the kernel's own short retries) or cannot get a
connection from the pool in time, the thread stores the error and stops. From then on every
`check!` raises that stored "busy" error, even though the lease itself is still valid and a retry a
few seconds later would have worked. In the other direction, any error that is not one of the
framework's "fatal" errors ends the thread with no trace: the error is not stored and thread error
reporting is switched off.

**Evidence.**

`gems/tamoz-sqlite/lib/tamoz/sqlite/lease.rb:82-90`:

```ruby
  renewed = adapter.__send__(:renew_lease, lease)
  @mutex.synchronize { @lease = renewed }
rescue FatalRuntimeFailure => error
  @mutex.synchronize do
    @error ||= error
    @stopping = true
  end
  break
```

`gems/tamoz-sqlite/lib/tamoz/sqlite/error.rb:5-16` — "busy" is marked both fatal and retryable:

```ruby
class Error < Tamoz::Error
  include Tamoz::FatalRuntimeFailure
...
class BusyError < Error
  CATEGORY = "sqlite_busy"
  RETRYABLE = true
```

`connection_pool.rb:104-106` — pool exhaustion raises the same class:

```ruby
if remaining <= 0
  raise BusyError, "SQLite connection checkout timed out"
```

`lease.rb:33` — silent death for anything else: `@thread.report_on_exception = false`.

Reproduction (throwaway test): open a writer with a 3-second lease, make `lease.renew` raise
`SQLite3::BusyException` for 1.6 seconds through the adapter's fault injector, then stop injecting.
The kernel tried 6 times and gave up once. 2.8 seconds into the 3-second lease, with the database
free again:

```
injected busy hits=6
check! raised Tamoz::SQLite::BusyError: lease.renew: SQLite remained busy
```

**Why it matters (failure story).** The default pool has 4 connections and a busy wait of a quarter of
a second with 5 retries. A backup, a long census read, or a burst of writers from other threads can
hold things up for a couple of seconds. The renewal thread gives up on its first failed try, although
with a 30-second lease it has two more scheduled tries before the lease would expire. The run then
fails with "storage is busy" at its next checkpoint, the work in flight is abandoned, and any unsafe
effect that was running becomes "unknown" and needs a human. A short stall becomes a lost turn.

**Deep dive.** `check!` (`lease.rb:42-52`) first re-raises the stored error, then validates the lease
in the database. So the database is the real judge of the lease; the stored error only needs to hold
truly final states (lease lost, clock rollback). A missed renewal is not final: the next tick, or the
in-transaction validation that every write already does, will tell the truth.

**Recommended fix.** In `renewal_loop`, rescue `BusyError` first and simply go round the loop again
(`next`). Keep the existing rescue for the truly final errors. Add a last `rescue StandardError` that
stores the error like the fatal branch does, so the thread never dies without a trace. Three short
lines, no new mechanism.

**How to prove the fix.** With the existing fault injector, make the first `lease.renew` transaction
raise `SQLite3::BusyException` past the retry limit, wait for two renewal ticks, and assert that
`guard.check!` still passes and the lease expiry moved forward. Today `check!` raises `BusyError`.

### 5. The eight-row claim window still starves a queued resume

Still open since functionality-audit-2026-09-15 (their finding "the eight-row claim window makes a
valid queued resume unreachable", F07-REL-01, rated major, reproduced there).

**What is wrong.** The claim looks at the 8 oldest unfinished requests. A fresh turn that arrived
while the thread is paused is skipped, not failed. If 8 such turns sit in front of the resume that
would un-pause the thread, the resume is outside the window and is never claimed. Nothing else moves
the 8 turns, so the thread is stuck.

**Evidence.** `gems/tamoz-sqlite/lib/tamoz/sqlite/request_inbox_claimer.rb:225-230`:

```ruby
WHERE thread_id = ? AND namespace = ?
  AND status NOT IN ('completed', 'failed')
ORDER BY enqueue_sequence
LIMIT ?
...
[lease.thread_id, lease.namespace, 8]
```

and `:171-172`: `next if early_turn?(row, reason)`. The file's last functional change predates the
audit's finding; the limit is unchanged.

**Why it matters.** A user waiting on an approval prompt who sends eight chat messages before
answering locks their own thread for good.

**Recommended fix.** The earlier audit's recommendation still fits and is small: keep the lease, the
single claim transaction and the deferral. When every row in the 8-row window was deferred as an
early turn, look up the oldest queued resume for the open work beyond the window and run it through
the same checks. Raising the number 8 only moves the hole.

**How to prove the fix.** The earlier audit's probe as a test: 8 queued turns on a paused thread,
then a resume; assert the next claim returns the resume.

### 6. The rule "no effect gets more than three attempts" is only enforced on one branch

**What is wrong.** The effect journal decision (ADR-016) says: "No effect gets more than three
attempts; past that it is `:unknown`." The dispatcher repeats this in a comment. But the limit is
checked only when the journal answers "reconcile". When a stale attempt is `prepared`, or `running`
with safety `read_only` or `idempotent`, the SQLite journal grants a new attempt every time, with no
upper bound. The in-memory journal used by the one-shot runtime does enforce the limit inside
`prepare`. So the two journals follow different rules for the same contract.

**Evidence.**

`gems/tamoz-agent-kernel/lib/tamoz/agent/effect_dispatcher.rb:12-15`:

```ruby
# An effect is never granted more than this many attempts in total. Beyond it a
# reconcilable effect is forced to `:unknown` rather than attempted again, so a
# reconciliation loop is impossible by construction.
MAX_ATTEMPTS = 3
```

Only use: `effect_dispatcher.rb:142` — `if decision.record.current_attempt >= MAX_ATTEMPTS`, inside
`run_reconciliation`.

`gems/tamoz-sqlite/lib/tamoz/sqlite/effect_preparation.rb:203-216` — unbounded grant:

```ruby
case safety_text
when 'read_only', 'idempotent'
  EffectAttemptLedger.grant_next!(
```

`gems/tamoz-agent/lib/tamoz/agent/runtime/effects_journal.rb:71-72` — the in-memory journal does check:

```ruby
attempt_number = existing ? existing.current_attempt + 1 : 1
return exhaust(existing, call.logical_key) if attempt_number > MAX_ATTEMPTS
```

`documentation/adr/adr-016-every-external-effect-is-journaled-and-ambiguity-stops-as-unknown.md:39-40`:
"No effect gets more than three attempts; past that it is `:unknown`."

Reproduction (throwaway test): six writers in a row each prepare and start the same `idempotent`
effect and never complete it. Every one is told to run it:

```
execute/attempt 1, execute/attempt 2, execute/attempt 3, execute/attempt 4, execute/attempt 5, execute/attempt 6
```

**Why it matters (failure story).** Model conversation calls are journaled as `idempotent`
(`session_effects.rb:105`). If one specific model call reliably kills the worker (out of memory on a
huge reply, a provider response that crashes the parser outside the tool-error path), every recovery
grants attempt 4, 5, 6 … and pays for the model call again each time. The journal, which is the one
place that counts attempts durably, never says stop. Each attempt also leaves another row and another
transition behind.

**Deep dive.** I did not find a second durable counter on this path: the request recovery code
(`request_inbox_recovery.rb`) has no attempt limit either. So the bound is not enforced elsewhere for
the durable worker (I did not read the worker loop in full; see "Not checked").

**Recommended fix.** Put the limit where the grant happens: in `EffectPreparation#prepare`, before
`grant_next!`, if `current_attempt >= limit` mark the head `unknown` (that is what the decided rule
says) and return that action. Pass the limit in from the journal's constructor so the SQLite gem
does not reach into the agent gem. Then delete the special case in `run_reconciliation`, since the
journal now answers for every branch.

**How to prove the fix.** The reproduction above as a test: assert the fourth `prepare` does not
return `:execute`. Today it does, and so do the fifth and sixth.

### 7. The effect census only sees the 10,000 oldest effects in the database

**What is wrong.** The effect census is a read of the effect table used as a general-purpose answer
to "what effects exist?". It reads the oldest 10,000 effects in the whole database, across all threads.
Three live features filter that list in Ruby:

- the model-call budget for a thread (the spending ceiling a profile sets),
- the "drained" answer of the status command (are there effects with an unknown outcome?),
- the reporting of finished model calls.

Once the database holds more than 10,000 effects, no new effect is ever in the list. Effect rows are
never deleted on a live thread, so every long-running install reaches that point. From then on the
budget counts zero model calls for every new thread, the status command reports "drained" while
unknown effects exist, and model-call reporting stops.

**Evidence.**

`gems/tamoz-sqlite/lib/tamoz/sqlite/effect_census.rb:23-25` and `:33`:

```sql
FROM tamoz_effects AS e
ORDER BY e.created_at_ms ASC, e.effect_key ASC
LIMIT ?
```
```ruby
def census(limit: 10_000)
```

`gems/tamoz-agent/lib/tamoz/agent/worker_runtime.rb:426-430` — the budget counts from that list:

```ruby
def budget_usage(thread_id)
  durable("budget usage for #{thread_id.inspect}") do
    model_calls = checkpoints.effect_census.count do |row|
      row[:thread_id] == thread_id && row[:operation].to_s.start_with?(*MODEL_CALL_OPERATIONS)
```

`gems/tamoz-agent/lib/tamoz/agent/worker.rb:404-410` — and the ceiling is enforced from that count:

```ruby
usage = @runtime.budget_usage(thread_id)
...
spent = usage.fetch(name, 0)
next unless spent >= limit
```

`gems/tamoz-agent-cli/lib/tamoz/agent/cli_worker_commands.rb:491-497`:

```ruby
effects = runtime.checkpoints.effect_census
...
blocked = effects.select { |row| row[:status] == :unknown }
... "drained" => pending.empty? && approvals.empty? && blocked.empty?,
```

`gems/tamoz-agent/lib/tamoz/agent/worker.rb:1347` — `effect_census(limit: 10_000).select do |row| … row.fetch(:thread_id) == thread_id`.

No `DELETE FROM tamoz_effect…` exists anywhere in `gems/tamoz-sqlite/lib` (searched). The only removal
is the cascade from the namespace row when a whole thread is purged (`migrations/0028.sql:219-221`).

Reproduction (throwaway test): 10,000 old succeeded effects, then one new effect completed as
`unknown` through the real journal:

```
census rows=10000 contains_new_unknown=false unknown_rows=0 seconds=0.033
```

**Why it matters (failure story).** A worker has been running for some weeks and the database holds
12,000 effects. A profile sets `model_calls: 60`. A new thread starts looping. `budget_usage` scans the
10,000 oldest rows, finds none for this thread, and reports 0 spent. The ceiling never trips and the
loop keeps paying for model calls. Meanwhile an operator runs the status command before a deploy. An
unsafe effect is `unknown` and needs a human, but the command says "drained".

There is also a cost side: each budget check sorts the whole effect table (there is no index on
`created_at_ms`), runs three sub-queries per row, and builds 10,000 hashes to count a handful.

**Deep dive.** The census was written as a diagnostic for evaluation runs, where the database is
small and fresh. It then became the data source for production decisions. The cap that keeps the
diagnostic cheap is what makes those decisions wrong. An index already exists that fits the real
questions: `idx_tamoz_effect_execution` on `(thread_id, namespace, execution_id)` serves any
per-thread query, as the purge check at `thread_purge.rb:120-128` already shows.

**Recommended fix.** Ask the database the question, per thread, behind the checkpoint store facade:

1. A count method: `SELECT COUNT(*) FROM tamoz_effects WHERE thread_id = ? AND operation LIKE …`
   for the budget. One indexed query, correct at any size.
2. An unresolved-effects method: `WHERE status IN ('unknown', 'reconcile')` for the status command.
3. Give the model-call reporter a `thread_id` filter in SQL instead of in Ruby.

Keep the census for evaluation use only. Write the retention rule for finished effect rows into a
future plan rather than building it now (owner rule: defer complexity); the natural seam is the
existing checkpoint pruner.

**How to prove the fix.** The reproduction above as two tests: with 10,001 effects, assert the budget
count for the newest thread is 1, and assert the status view lists the new unknown effect. Both fail
today (0 and absent).

### 8. Every journal step re-reads all attempts outside the transaction that just changed them

**What is wrong.** `prepare`, `start`, `complete`, `reconcile` and `resolve` each commit their
transaction and then call `@record_reader.fetch` on a second connection checkout. That fetch is not in
a transaction (`DatabaseKernel#read` issues no `BEGIN`), and it reads the head row and the attempt
rows in two separate statements. It also loads every attempt's result and error blob, checks each
digest, decodes it, and re-encodes it to confirm it is canonical.

**Evidence.**

`gems/tamoz-sqlite/lib/tamoz/sqlite/effect_preparation.rb:257-261`:

```ruby
Tamoz::Graph::EffectDecision.new(
  action:,
  record: @record_reader.fetch(effect_key),
  attempt_token: granted_token
)
```

`database_kernel.rb:69-79` — `read` yields a connection with no `BEGIN`.
`effect_record_reader.rb:26-41` — two statements; `:137-145` — verify, load, dump for each blob.

**Why it matters.** Two things. First, the decision and the record it carries can disagree: between the
commit and the fetch, a late completion from an old owner can change the row, so the caller gets
`action: :execute` with a record whose head is already `reconcile`. The dispatcher reads
`decision.record.current_attempt` and the attempt list from that record. Second, cost: one normal
effect does three fetches, and each one decodes and re-encodes every stored model reply for that
effect. With retries, the work grows with the square of the attempt count.

**Recommended fix.** Read the record inside the transaction that made the change (pass `tx` to the
reader) and return it from the block. That removes the second checkout and the gap in one move.
`start` does not need result blobs at all; if the callers only use its return value for status, return
the status.

**How to prove the fix.** Using the fault injector's `after_commit` point on `effect.prepare`, complete
the attempt from a second connection, and assert the returned decision's record still matches the
decision's action. Today the record shows the later state.

### 9. An unexpected error from the real call leaves the attempt "running"

**What is wrong.** `execute_outcome` records a failed attempt for tool errors and an unknown attempt for
"outcome unknown" errors. Any other exception from the real call passes straight through and the
attempt stays `running`. If the same worker tries the step again inside the attempt time limit
(60 seconds by default), the journal answers "wait", and the session code turns that into
"another owner still holds effect …" — but the owner is the same worker with the same fence.

**Evidence.**

`gems/tamoz-agent-kernel/lib/tamoz/agent/effect_dispatcher.rb:179-204` rescues only
`Tamoz::Tools::ToolError` and `Tamoz::EffectUnknownError`.

`gems/tamoz-sqlite/lib/tamoz/sqlite/effect_preparation.rb:175-177`:

```ruby
if attempt_deadline > now && attempt_fence == lease.fence
  action = :wait
  next
```

`gems/tamoz-agent-session/lib/tamoz/agent/session_work.rb:130`:

```ruby
raise LeaseLostError, "another owner still holds effect #{call.effect_key}" if call.status == :wait
```

**Why it matters.** The error a person sees points at a lease fight that did not happen, and the real
cause (the first exception) is one step removed. For an unsafe effect the row then sits in `running`
until a later lease change turns it into `unknown`.

**Recommended fix.** In `execute_outcome`, add one `rescue StandardError` that records the attempt as
`:unknown` (the call was sent; we cannot tell what it did) and re-raises. That uses the existing
`complete_exceptional_attempt` path. I mark the frequency as suspected: it needs a list of which
non-tool errors the capability layer can raise. That would confirm how often this is hit.

**How to prove the fix.** Dispatcher test with a `perform` block that raises `RuntimeError`; assert
the journal's attempt is `unknown`, not `running`.

### 10. `checkout_timeout` is a setting nothing uses

**What is wrong.** The limits object validates a `checkout_timeout` (default 1 second). The pool only
uses it as a default argument. Every caller passes its own deadline, built from `operation_timeout`
(5 seconds). So the setting has no effect, and a reader of the limits is misled about how long a
checkout can block.

**Evidence.** `connection_pool.rb:55`: `def with_connection(deadline: monotonic_now + limits.checkout_timeout)`.
Callers: `database_kernel.rb:33`, `database_kernel.rb:71`, `backup.rb:87` — all pass `deadline:`.

**Recommended fix.** Delete `checkout_timeout` from `Limits` and make `deadline:` a required argument.

**How to prove the fix.** The test suite still passes with the field removed.

### 11. While one thread waits on a busy database, every other Ruby thread in the process is frozen

**What is wrong.** Each connection is given a busy wait of a quarter of a second through
`busy_timeout=`. With the installed SQLite library for Ruby (sqlite3 gem 2.9.5), that wait happens
inside the C library while it holds Ruby's global lock. So when one thread waits for a database lock,
no other Ruby thread in the worker runs: not the lease renewal thread, not a stop request from the
user, not the reader of a model's network reply. The kernel retries up to 5 more times, so one
contended write can freeze the whole process in six quarter-second blocks.

**Evidence.**

`gems/tamoz-sqlite/lib/tamoz/sqlite/connection_pool.rb:31`:

```ruby
database.busy_timeout = (limits.busy_timeout * 1_000).ceil
```

Reproduction (throwaway script, sqlite3 gem 2.9.5 from the project's bundle): one connection holds a
write lock; a second connection with `busy_timeout = 250` tries `BEGIN IMMEDIATE`; a third Ruby thread
sleeps 5 milliseconds in a loop and records the longest gap it saw.

```
sqlite3 gem 2.9.5; busy wait=0.282s; longest pause of another Ruby thread=0.285s
```

The same script with the gem's other setter, `busy_handler_timeout = 250`:

```
sqlite3 gem 2.9.5; busy wait=0.251s; longest pause of another Ruby thread=0.006s
```

**Why it matters.** This turns ordinary lock waiting into whole-process stalls, and it feeds
finding 4: the renewal thread cannot even start its renewal while another thread sits in a busy wait.
It only bites when more than one connection writes at the same time (several threads in one worker,
or a second process such as the command line or a backup), which is exactly when the lease and stop
machinery need to stay responsive.

**Deep dive.** The kernel already has its own wait loop: `DatabaseKernel#transaction`
(`database_kernel.rb:54-62`) catches the busy error and sleeps in Ruby with backoff, under one
overall deadline. A Ruby `sleep` lets other threads run. So the C-level wait is a second, hidden wait
stacked inside the first one.

**Recommended fix.** One line: use `busy_handler_timeout=` instead of `busy_timeout=` in
`ConnectionPool.open`. It waits the same time but lets other Ruby threads run. (An even smaller
design is to set the C-level wait to zero and rely only on the kernel's retry loop, but that changes
the retry counts, so the one-word swap is the safer step.)

**How to prove the fix.** The probe above as a test against a pool connection: hold a write lock on
a raw connection, start a transaction through the adapter, and assert a ticker thread never pauses for
more than, say, 50 milliseconds. Today it pauses for the full quarter second.

### 12. A late "failed" receipt moves an effect out of "unknown" with no flag

**What is wrong.** When a new owner finds an unsafe effect still `running` from the old owner, it marks
the effect `unknown` and stops, so a human can decide. The effect journal decision (ADR-016) states
the rule: unsafe effects "become `:unknown` and block the turn until a human resolves them on the
exact effect, with an audit record" (`adr-016-…md:38-39`). The session code says the same:

`gems/tamoz-agent-session/lib/tamoz/agent/session.rb:410-411`:

```ruby
# Human resolution of an effect the framework refused to guess about. This is the
# only way a `:unknown` effect leaves that state; nothing automatic can.
```

But `complete` does not check the lease (late receipts are kept on purpose) and it accepts an attempt
whose status is `unknown`. If the old owner's call then ends with a tool error, its late
`complete(failed)` changes the head from `unknown` to `failed`. The "needs reconciliation" flag stays
off, and the audit row says `late: false`, because the attempt number still equals the head's current
attempt.

**Evidence.**

`gems/tamoz-sqlite/lib/tamoz/sqlite/effect_completion.rb:91` — `unless %w[running unknown].include?(attempt_status)`.

`effect_completion.rb:143-150` — the catch-all branch overwrites the head, whatever it was:

```ruby
UPDATE tamoz_effects
SET status = ?, updated_at_ms = ?
WHERE effect_key = ? AND current_attempt = ?
```

`effect_completion.rb:175` — `evidence: { 'late' => attempt_number != head_current_attempt }`.

Reproduction (throwaway test): owner 1 prepares and starts an `unsafe` effect and releases its lease;
owner 2 prepares the same effect; then owner 1's journal handle completes it as failed.

```
new owner prepare: action=unknown head=unknown
late complete(failed) from old owner (lease released): head=failed requires_reconciliation=false
next prepare: action=failed
```

**Why it matters (failure story).** Owner 1 stalls (see findings 4 and 11) and loses its lease while an
unsafe call is in flight. Owner 2 stops the turn as `unknown` and a person is asked to look. Seconds
later owner 1's call times out and is recorded as a failed, repairable tool error. The effect now
replays as `:failed` with a repairable error, so the repair path may run the unsafe action again,
although a timeout does not prove the first call did nothing. The person who was asked finds the
effect no longer `unknown`, with nothing in the record saying the verdict came from a fenced-out owner.

**Deep dive.** A late *success* is handled with care in the same method: on a `failed` or `abandoned`
head it sets `reconcile` and the flag (`effect_completion.rb:130-141`). The late *failure* on an
`unknown` head has no such branch and falls into the catch-all. The decision
record's threat table only covers the other direction: late receipts "are retained without
overwriting a succeeded head" (`adr-016-…md:65`). An `unknown` head is not protected the same way.

**Recommended fix.** In `complete`, when the head is `unknown`, keep the head as it is, store the
receipt on the attempt as evidence for the person who will resolve it, and set
`requires_reconciliation = 1`. That is one more `elsif` beside the existing late-success branch. If
the owner would rather let a late receipt settle an unknown effect, that is a change to the decided
rule and the decision record must be updated in the same change.

**How to prove the fix.** The reproduction above as a test: assert the head is still `unknown` after
the old owner's late `complete(failed)`. Today it is `failed`.

### 13. Nothing in production calls the checkpoint pruner, and it would be slow if something did

**What is wrong.** Three linked points.

1. The store has a checkpoint pruner, but no code in any gem's `lib` folder calls it. Only one test
   does. So on a live thread every checkpoint (a full copy of the graph state per step), every request
   row, every pending-activation row and every effect row (finding 7) stays until the whole thread is
   deleted. The database only grows.
2. If the pruner is called, its candidate query checks each checkpoint against two other tables with
   no usable index. SQLite scans the whole requests table and the whole pending-activations table once
   per checkpoint, for all threads, inside a write transaction that holds the single write lock.
   The columns that point at a checkpoint (`parent_id`, `checkpoint_id`, `base_checkpoint_id`,
   `consumed_by`) have no index either, and with foreign keys switched on SQLite must search each of
   them again for every checkpoint it deletes.
3. One index is a duplicate: `idx_tamoz_request_queue` covers the same columns as the unique rule
   already on the table, so every request insert maintains two identical indexes.

**Evidence.**

Search for callers: `grep -rn "\.prune(" gems/*/lib` finds only the definitions
(`checkpoint_store.rb:60`, `checkpoint_pruner.rb:19`) and an unrelated context pruner. The one real
caller is `test/agent_session_operations_test.rb:76`.

`gems/tamoz-sqlite/lib/tamoz/sqlite/checkpoint_pruner.rb:63-69`:

```sql
AND NOT EXISTS (
  SELECT 1 FROM tamoz_pending_activations p
  WHERE p.base_checkpoint_id = c.id OR p.consumed_by = c.id
)
AND NOT EXISTS (
  SELECT 1 FROM tamoz_requests r WHERE r.checkpoint_id = c.id
)
```

Query plan on a fresh schema built by the real migrator (`EXPLAIN QUERY PLAN`, throwaway script):

```
SEARCH c USING INDEX idx_tamoz_checkpoint_execution (thread_id=? AND namespace=?)
CORRELATED SCALAR SUBQUERY 1
SCAN p
CORRELATED SCALAR SUBQUERY 2
SCAN r
```

Index list of `tamoz_requests` (`PRAGMA index_list`): `idx_tamoz_request_queue` beside
`sqlite_autoindex_tamoz_requests_2`, both on `(thread_id, namespace, enqueue_sequence)`
(`migrations/0028.sql:151` and `:160-161`).

The effect census has the same shape of problem: its plan is `SCAN e` then
`USE TEMP B-TREE FOR ORDER BY` (see finding 7).

**Why it matters.** A chat thread that lives for months keeps every state copy it ever wrote. Backups,
integrity checks and the full-table reads in findings 7 and 13 all slow down together, and the slow
ones hold locks that feed findings 4 and 11. The day someone wires the pruner in to fix the growth,
it will take time proportional to (checkpoints in the thread) × (requests in the whole database)
while blocking every other writer.

**Recommended fix.**

- Indexes (small, do now, in the next schema ordinal): add an index on `tamoz_requests(checkpoint_id)`,
  on `tamoz_pending_activations(base_checkpoint_id)` and `(consumed_by)`, and on
  `tamoz_checkpoints(parent_id)`. Drop `idx_tamoz_request_queue`. Split the `OR` in the pruner into
  two `NOT EXISTS` so each can use its index.
- Retention (owner decision): either wire `prune` into the place a turn finishes, with a fixed
  `keep`, or delete the pruner until a retention rule is decided. A pruner nothing calls is code for
  a case that does not happen. This belongs in a short future plan together with the effect-row
  retention from finding 7.

**How to prove the fix.** A schema test that runs `EXPLAIN QUERY PLAN` on the pruner's candidate
query and asserts no line starts with `SCAN`. It fails today. For the duplicate index: assert
`PRAGMA index_list('tamoz_requests')` has two entries, not three.

## What is good here (short)

- Every write transaction starts with `BEGIN IMMEDIATE`, so there are no lock upgrades in the middle of
  a transaction. Busy errors are retried with backoff under one overall deadline.
- Safety settings are set and then read back on every connection: write-ahead logging, full sync,
  foreign keys on (`connection_pool.rb:40-47`).
- Lease checks happen inside the same transaction as the write they protect, using the database's own
  clock, with a guard against the clock moving backwards. Fences only go up.
- Effect keys are built from the request (thread, execution, task, operation, canonical arguments),
  never from the answer. A changed request under the same key is refused.
- A finished receipt cannot be overwritten with a different one; the SQL updates carry the old status in
  their `WHERE` clause and check the changed-row count.
- A running unsafe effect found by a new owner becomes `unknown` and is not run again.
- The schema is one checksummed file applied in one transaction; a database of any other version is
  refused, in line with the no-backward-compatibility decision (ADR-059).
- All SQL uses bound parameters. The only interpolated values are a fixed select list and an
  integer-coerced setting.
- The human-resolution hole from the September audit is fixed and has the scope check.
- The checkpoint commit (`checkpoint_committer.rb`) is one fenced transaction: lease check, insert,
  consumed activations, request transition and head advance, with the owner and fence in the final
  `WHERE` clause. I found nothing to change there.

## Not checked (be honest)

- `memory_store.rb`, `schedule_store.rb`, `circuit_store.rb`, `verification_store.rb`,
  `approval_*`, most `comms_*` files, `backup.rb`, `thread_tombstone.rb`,
  `boundary_registry.rb` and `boundary_source_audit.rb` — not read, or only skimmed.
- `checkpoint_appender.rb`, `request_inbox_recovery.rb`, `request_inbox_transitions.rb` — only
  searched, not read end to end.
- The effect journal decision record (ADR-016): I read its rules and threat table (lines 34-40 and
  56-68), not the whole file. The pinned-authority record (ADR-063): not read; I relied on the summary
  in `AGENTS.md`.
- The worker loop in `gems/tamoz-agent` (how many times a crashed request is recovered). Finding 6
  says I found no durable attempt limit on the SQLite path; a limit in the worker loop would lower
  its severity.
- Whether the foreign-key searches on checkpoint delete are as slow as SQLite's documentation says for
  un-indexed child columns. I confirmed the missing indexes and the candidate query's plan, but did
  not time a prune on a large database.
- Write-ahead log file growth. There is an auto-checkpoint setting but no size limit and no explicit
  truncating checkpoint anywhere in the gem (searched for `wal_checkpoint` and `journal_size_limit`:
  no hits). A long reader could let the log grow; not measured.
- The comms outbox takes `now` from the caller's clock while leases use the database clock. Not traced.
- I ran no existing test files, only seven throwaway tests and one timing script of my own, and no real model.
