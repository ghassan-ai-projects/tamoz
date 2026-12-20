# Foundation gems (graph, concurrency, cancellation, core) — deep audit, 2026-12-19

Scope: `gems/tamoz-graph`, `gems/tamoz-concurrency`, `gems/tamoz-cancellation`, `gems/tamoz-core`.
Nothing in the repo was changed. Reproduction scripts were run from a scratch folder outside the repo; each one is
copied into the finding it supports so it can be run again.

How to run a script from this report:

```sh
export PATH="$HOME/.rbenv/bin:$HOME/.rbenv/versions/3.3.11/bin:$PATH"
ruby -Igems/tamoz-core/lib -Igems/tamoz-cancellation/lib -Igems/tamoz-concurrency/lib -Igems/tamoz-graph/lib script.rb
```

## What I read (files and how much of each)

Read in full, line by line:

- `gems/tamoz-cancellation/lib`: every file (`cancellation_token.rb`, `race.rb`, `sleep.rb`, `stops.rb`, `trap.rb`,
  `process_group.rb`).
- `gems/tamoz-concurrency/lib`: every file (`pool.rb`, `pool/base.rb`, `pool/inline.rb`, `pool/threads.rb`,
  `pool/thread_run.rb`, `pool/thread_limits.rb`, `stream_sink.rb`, `concurrency/event_stream.rb`,
  `concurrency/drain.rb`, `concurrency.rb`).
- `gems/tamoz-graph/lib`: `executor.rb`, `task_execution.rb`, `superstep_results.rb`, `subgraph_runtime.rb`,
  `fork_executor.rb`, `execution_checkpoints.rb`, `state_manager.rb`, `reducers.rb`, `interrupt.rb`,
  `memory_checkpointer.rb`, `memory_checkpointer/writer.rb`, `run_coordinator.rb`, `planner.rb`.
- `gems/tamoz-core/lib`: `context.rb`, `immutable.rb`.

Read in part (the sections named):

- `gems/tamoz-graph/lib/tamoz/graph/compiled.rb`: constructor, `call_many`, `pool_for`, `build_pools`, the private
  dispatch methods (about 80 of 260 lines).
- `gems/tamoz-core/lib/tamoz/error.rb`: the class list and the first 30 and last 80 lines.
- `gems/tamoz-core/lib/tamoz/core.rb`: lines 10 to 24. `configuration.rb`: the defaults.
- Callers outside my area, only to confirm impact: `gems/tamoz-agent/lib/tamoz/agent/worker.rb` lines 225 to 241,
  `gems/tamoz-agent-session/lib/tamoz/agent/work_delegation.rb` lines 25 to 62.
- `test/graph_subgraph_fanout_test.rb` (first 75 lines), `docs/GRAPH_SURFACE_AUDIT.md`, `docs/public-api.json` (the
  four packages in scope).

Searched but not read end to end: the other graph files (for `__send__`, `const_get`, `private_constant`,
`rescue Exception`, `Timeout.timeout`), and the earlier audits in `docs/audits/` and `docs/CODE_QUALITY.md` for the
words "call_many", "stuck worker", "circuit open", "pool_worker_failure". None of the findings below appears there.

## Summary table

Read finding 12 with the first three: it was found last but is one of the most important.

| # | Finding | Severity | Confidence | Effort |
|---|---|---|---|---|
| 1 | A child graph that pauses to ask a question fails its parent when started with the fan-out call (`call_many`) | High | Confirmed by reproduction | M |
| 2 | The thread pool's "stuck worker" count only goes up, so a graph's shared pool locks itself for the life of the process | High | Confirmed by reproduction | S |
| 3 | A node that raises a non-standard Ruby error (for example `NotImplementedError`) leaves no failure record and, with threads, cancels the caller's shared stop token; leaving a stream early cancels it too | High | Confirmed by reproduction | S |
| 4 | A time budget that runs out inside a node is recorded as a permanent failure; the same budget running out between steps is recorded as a cancel | Medium | Confirmed by reproduction | S |
| 5 | `thread.join rescue Exception` does not rescue `Exception`; sibling children can be left running | Medium | Confirmed by reproduction | S |
| 6 | The pool wakes up about 770 times a second while it waits for nodes | Low | Confirmed by reproduction (count measured; cost not measured) | S |
| 7 | Eighteen graph names are public but not in the published surface (twelve unused outside, six used by other gems), and "private" methods are called through `__send__` in 50 places | Medium | Confirmed by reading and by script | M |
| 8 | Four error classes sit outside the `Tamoz::Error` family | Low | Confirmed by reading | S |
| 9 | A cancel callback that raises is swallowed without a trace | Low | Confirmed by reading | S |
| 10 | "Legacy" constants are part of the published surface although the owner rule says no backward compatibility before 1.0 | Low | Confirmed by reading | S |
| 11 | Small items: event stream reads shared fields without the lock after a timed-out join; the in-memory checkpointer re-runs finished sibling nodes after a cancel; quadratic `union` reducer | Low | Confirmed by reading | S |
| 12 | A step whose results cannot be merged (two nodes write one value, or the results are too big) leaves the thread stored as `running`; every continue runs the nodes again and fails the same way | High | Confirmed by reproduction | S |

## Findings

### 1. A pausing child fails its parent under the fan-out call

**What is wrong.** `Compiled#call_many` runs each child graph on its own new thread. A child that pauses to ask a
human does so with `throw :tamoz_interrupt`. The matching `catch` lives on the parent task's thread (in the pool).
A `throw` cannot cross threads, so Ruby turns it into `UncaughtThrowError`, and the parent node is recorded as
failed. The single-child call (`Compiled#call`) pauses correctly.

**Evidence.**

`gems/tamoz-graph/lib/tamoz/graph/subgraph_runtime.rb:31-38`:

```ruby
threads = inputs.zip(indexes).map do |input, call_index|
  Thread.new do
    Thread.current.report_on_exception = false
    call_at(child, input, context, call_index)
  end
end
threads.each { |thread| thread.join rescue Exception }
threads.map(&:value)
```

`gems/tamoz-graph/lib/tamoz/graph/subgraph_runtime.rb:81-82` (reached from `call_at` when the child is paused):

```ruby
when :paused
  answer = Tamoz.interrupt(interrupt_descriptor(child, latest), context)
```

`gems/tamoz-graph/lib/tamoz/graph/interrupt.rb:31-37`:

```ruby
def call(descriptor)
  index = @call_index
  @call_index += 1
  return @resume_values.fetch(index) if @resume_values.key?(index)
  ...
  throw(:tamoz_interrupt, { "task_id" => task_id, "call_index" => index, ... })
```

`gems/tamoz-concurrency/lib/tamoz/pool/base.rb:43` holds the only `catch(:tamoz_interrupt)`.

Reproduction (run today, output below):

```ruby
require "tamoz/core"; require "tamoz/cancellation"; require "tamoz/concurrency"; require "tamoz/graph"
def build(mode)
  child = Tamoz.graph(name: "ask-child", version: "1") do
    state :label, default: ""
    state :answer, default: ""
    node(:ask, implementation_name: "ask.child", version: "1") do |state, context|
      { answer: Tamoz.interrupt({ "question" => state[:label] }, context).to_s }
    end
    edge Tamoz::START, :ask
    edge :ask, Tamoz::END
  end.compile
  Tamoz.graph(name: "ask-parent-#{mode}", version: "1") do
    state :answers, reduce: :append, default: []
    node(:fan, implementation_name: "ask.parent.#{mode}", version: "1") do |_state, context|
      outs = mode == :one ? [child.call({ label: "a" }, context)] : child.call_many([{ label: "a" }, { label: "b" }], context)
      { answers: outs.map { |o| o.fetch(:answer) } }
    end
    edge Tamoz::START, :fan
    edge :fan, Tamoz::END
  end.compile(checkpointer: Tamoz::Graph::MemoryCheckpointer.new)
end
%i[one many].each do |mode|
  r = build(mode).invoke({}, thread: "t:#{mode}", request_id: "r1", execution_id: "e1", concurrency: :inline)
  puts "#{mode}: status=#{r.status} interrupts=#{r.interrupts.length} errors=#{r.errors.map { |e| e.original.class }.inspect}"
end
```

```
one: status=paused interrupts=1 errors=[]
many: status=failed interrupts=0 errors=[UncaughtThrowError]
```

**Why it matters.** `call_many` is used in production by work delegation
(`gems/tamoz-agent-session/lib/tamoz/agent/work_delegation.rb:38` and `:58`): as soon as the agent delegates two or
more briefs at once, the fan-out path runs. If any one of those child agents needs to pause (for example to ask
for an approval), the parent turn does not pause and wait. It is stored as a failed checkpoint with an error the
user cannot act on. With one brief the same child pauses fine, so the behaviour depends on how many briefs the
model happened to send. I did not check whether today's child agent roles can pause; if they cannot, this is
latent, but nothing in `call_many` or its comment says pausing is unsupported.

**Deep dive.** The pool wraps every node in `catch(:tamoz_interrupt)` and turns a caught throw into a
`TaskResult::Interrupted`, which the executor stores as a paused checkpoint. That design assumes the node and its
interrupt run on the same thread. `call_many` breaks the assumption by starting raw threads.

Two more problems sit on the same path and would remain even if the throw were carried across:

- The children share one `InterruptCursor` (it rides on the parent task's context). Its counter is not locked
  (`interrupt.rb:32-33`). Which child gets call index 0 and which gets 1 would depend on thread timing. On resume,
  the stored answers are looked up by that index, so an answer could be handed to the wrong child.
- The threads are not bounded by the pool. `call_many` with 500 inputs starts 500 threads, outside the pool size
  (default 8) and outside `max_tasks_per_step`. The production caller slices by a batch size, so this is not hit
  today.

**Recommended fix (least machinery).** Keep the parallel phase for children that can run to the end, and do the
pause on the caller's thread, in input order:

1. In the child thread, wrap `call_at` in `catch(:tamoz_interrupt)` and return a "wants to pause" marker instead of
   letting the throw escape.
2. After all threads are joined, for each child that returned the marker, in input order, call
   `call_at(child, input, context, call_index)` again on the caller's thread. That call re-reads the child's stored
   checkpoint, sees it paused, and calls `Tamoz.interrupt` on the right thread, with a call index that is the same
   on every run.

The seam is the body of `SubgraphRuntime#call_many` only. No new class. If the owner would rather not support
pausing in fan-out at all, the alternative is one line that raises a clear `ConfigurationError`, plus a sentence in
`.agent/rules/subgraphs.md`. That is a decision for the owner.

**How to prove the fix.** Add to `test/graph_subgraph_fanout_test.rb`: the script above as a test, asserting
`result.paused?` and two interrupts' worth of questions over successive resumes, then resume with answers "A" and
"B" and assert the final state is `["A", "B"]` in input order. It fails today with `status=failed`.

---

### 2. The "stuck worker" count only goes up and locks the shared pool for good

**What is wrong.** When a run is cancelled, the thread pool waits a grace period (default 1 second) for running
nodes. Any node still running after that is counted as "stuck". The count is never reduced, even when the node
finishes a moment later. When the count reaches the pool size (default 8) the pool refuses all work with
`PoolCircuitOpenError`, and nothing ever closes it again. Each compiled graph builds its pool once and keeps it, so
the graph cannot run with threads again until the process restarts. Threads is the default mode.

**Evidence.**

`gems/tamoz-concurrency/lib/tamoz/pool/threads.rb:45-52`:

```ruby
def record_stuck(count)
  return if count.zero?

  @state_mutex.synchronize do
    @stuck_workers += count
    @circuit_open = true if @stuck_workers >= stuck_worker_limit
  end
end
```

There is no other write to `@stuck_workers` or `@circuit_open` in the gem.

`gems/tamoz-concurrency/lib/tamoz/pool/thread_run.rb:143-148` decides "stuck" as "still marked active when the
grace ran out":

```ruby
active_jobs = @active_mutex.synchronize { @active.values.to_h }
stuck_jobs = active_jobs.reject { |index, _worker_name| @collected.key?(index) }
```

`gems/tamoz-graph/lib/tamoz/graph/compiled.rb:200-207` builds one pool per compiled graph, for its whole life:

```ruby
def build_pools(pools)
  return pools if pools

  {
    inline: Pool.for(:inline, max_tasks: limits.max_tasks_per_step),
    threads: Pool.for(:threads, max_tasks: limits.max_tasks_per_step)
  }.freeze
```

`gems/tamoz-core/lib/tamoz/configuration.rb:13-14`: `concurrency: :threads, pool_size: 8`.

Reproduction (pool size 2 and a short grace, to keep it quick):

```ruby
require "tamoz/core"; require "tamoz/cancellation"; require "tamoz/concurrency"
pool = Tamoz::Pool.for(:threads, size: 2, cancellation_grace: 0.05)
2.times do |i|
  token = Tamoz::CancellationToken.new
  Thread.new { sleep 0.02; token.cancel!("shutdown") }
  r = pool.map([1], cancellation: token) { |x| sleep 0.3; x }   # only slow: done 0.25 s after the grace
  puts "run #{i}: #{r.map { |t| t.class.name.split('::').last }.inspect} stuck=#{pool.stuck_workers} open=#{pool.circuit_open?}"
end
sleep 0.5
puts "after the slow tasks finished: pool threads alive=#{Thread.list.count { |t| t.name.to_s.start_with?('tamoz-pool') }} stuck=#{pool.stuck_workers} open=#{pool.circuit_open?}"
begin
  pool.map([1]) { |x| x }
rescue => e
  puts "next healthy map: #{e.class}: #{e.message}"
end
```

```
run 0: ["Stuck"] stuck=1 open=false
run 1: ["Stuck"] stuck=2 open=true
after the slow tasks finished: pool threads alive=0 stuck=2 open=true
next healthy map: Tamoz::PoolCircuitOpenError: thread pool circuit is open after 2 stuck workers
```

No thread is stuck at the end, yet the pool is closed for good.

The same thing through the graph's public API (pool size set to 2 to keep it short; the default is 8). A stream
consumer leaves while a 1.4-second node is running, twice:

```ruby
require "tamoz/core"; require "tamoz/cancellation"; require "tamoz/concurrency"; require "tamoz/graph"
Tamoz.configure { |c| c.pool_size = 2 }
g = Tamoz.graph(name: "slow-stream", version: "1") do
  state :n, default: 0
  node(:model_call, implementation_name: "slow.stream.model", version: "1") { |_s, _c| sleep 1.4; { n: 1 } }
  edge Tamoz::START, :model_call
  edge :model_call, Tamoz::END
end.compile(checkpointer: Tamoz::Graph::MemoryCheckpointer.new)
pool = g.pool_for(:threads)
pool.stuck_worker_limit.times do |i|
  stream = g.stream({}, thread: "t#{i}", request_id: "r#{i}", concurrency: :threads, join_grace: 0.1)
  stream.each { |part| break if part.type.to_s == "task_start" } rescue nil
  sleep 1.2
  puts "consumer #{i} left early: stuck=#{pool.stuck_workers} open=#{pool.circuit_open?}"
end
sleep 2
g.invoke({}, thread: "fresh", request_id: "fresh", concurrency: :threads) rescue puts "next invoke on a fresh thread: #{$!.class}: #{$!.message}"
```

```
consumer 0 left early: stuck=1 open=false
consumer 1 left early: stuck=2 open=true
next invoke on a fresh thread: Tamoz::PoolCircuitOpenError: thread pool circuit is open after 2 stuck workers
```

**Why it matters.** A node's normal work is a model call that takes many seconds. Any cancel of the graph token
while such a call is in flight (a stream consumer closing early, which `StreamSink#close` turns into a cancel at
`gems/tamoz-concurrency/lib/tamoz/stream_sink.rb:119`; a shutdown that is later called off; a recovery path) adds
one to the count. After eight such events in a long-lived process, every later run of that graph raises
`PoolCircuitOpenError` before any node starts. The error message says "8 stuck workers" while `Thread.list` shows
none, which sends whoever debugs it in the wrong direction.

The second caller makes the machinery look odd from the other side:
`gems/tamoz-agent/lib/tamoz/agent/worker.rb:235-241` builds a new pool on every call, so there the count can never
reach the limit and the circuit does nothing at all.

**Deep dive.** The intent is sound: threads cannot be killed safely in Ruby, so a pool that keeps losing workers to
hung code should stop accepting work instead of leaking threads without bound. The flaw is that the code counts
"did not finish within the grace" as "lost for ever". The worker thread does finish its node later, runs
`clear_active` (`thread_run.rb:58` and `:65`), and exits. Nobody hears about it, because the `ThreadRun` object
that owned it is already gone.

Related, same path: the late worker keeps running the node after `map` has returned and the run was reported as
cancelled. If a new run of the same task starts in that window, the node body runs twice at the same time. The
effect journal is what protects external calls there; I did not audit that side (it is outside these four gems).

**Recommended fix (least machinery).** Count workers that are stuck *now*, not ever. In `ThreadRun#work_loop`'s
`ensure`, after `clear_active`, call a second callback (`on_recovered`) if this worker had been reported stuck
(`mark_stuck_jobs` can remember the stuck threads in a set under the lock it already takes);
`Threads` decrements `@stuck_workers` and sets `@circuit_open = false` when the count is back under the limit.
That is one more lambda and about six lines. If the owner prefers even less, delete the circuit and the counter
and keep only the `TaskResult::Stuck` result; then say so in the README. Either is simpler than what is there.

**How to prove the fix.** A test in the pool's test file with the script above: after `sleep 0.5`, assert
`pool.stuck_workers == 0`, `refute pool.circuit_open?`, and that `pool.map([1]) { _1 }` returns a `Succeeded`.
It fails today on all three.

---

### 3. A non-standard Ruby error from a node: no failure record, and the caller's stop token is cancelled

**What is wrong.** The pool turns a node's `StandardError` into a `Failed` result. Anything else (`NotImplementedError`,
which is a `ScriptError` and is what Ruby raises for an unimplemented abstract method; `LoadError` from a lazy
`require`; `SystemStackError`) is not caught there. Two things then happen:

- In both pool modes the raw exception leaves `invoke`. No failed checkpoint is written; the stored checkpoint
  stays `running`. There is no `RunResult`.
- In threads mode the worker also cancels the token it was given, with the reason `pool_worker_failure`. That
  token is the caller's own: the graph context's token, or the worker's process-wide stop token.

**Evidence.**

`gems/tamoz-concurrency/lib/tamoz/pool/base.rb:43-47`:

```ruby
outcome = catch(:tamoz_interrupt) do
  [NORMAL_RESULT, block.call(item)]
rescue StandardError => e
  return failed_result(index, e)
end
```

`gems/tamoz-concurrency/lib/tamoz/pool/thread_run.rb:61-63`:

```ruby
rescue Exception => e # rubocop:disable Lint/RescueException
  @results << [:fatal, current_index, e]
  @token.cancel!('pool_worker_failure')
```

`gems/tamoz-agent/lib/tamoz/agent/worker.rb:235-241` passes the worker's stop token (`@cancellation`, the one
`stop!` cancels and `stopping?` reads at lines 87-88) into a threads pool:

```ruby
pool = Tamoz::Pool.for(
  @concurrency > 1 ? :threads : :inline,
  size: @concurrency, max_tasks: @batch, cancellation: @cancellation
)
pool.map(entries) { |entry| advance_thread(entry) }
```

Reproduction:

```ruby
require "tamoz/core"; require "tamoz/cancellation"; require "tamoz/concurrency"; require "tamoz/graph"
%i[inline threads].each do |mode|
  cp = Tamoz::Graph::MemoryCheckpointer.new
  g = Tamoz.graph(name: "abstract-#{mode}", version: "1") do
    state :n, default: 0
    node(:todo, implementation_name: "abstract.todo.#{mode}", version: "1") { |_s, _c| raise NotImplementedError, "subclass must implement" }
    edge Tamoz::START, :todo
    edge :todo, Tamoz::END
  end.compile(checkpointer: cp)
  shared = Tamoz::CancellationToken.new
  ctx = Tamoz::Context.new(run_id: "r", execution_id: "e1", request_id: "r1", cancellation: shared)
  begin
    g.invoke({}, thread: "t", request_id: "r1", execution_id: "e1", concurrency: mode, context: ctx)
  rescue Exception => e
    puts "#{mode}: invoke raised #{e.class}; latest checkpoint status=#{cp.latest(thread_id: 't', namespace: [])&.status.inspect}; shared token cancelled=#{shared.cancelled?} reason=#{shared.reason.inspect}"
  end
end
```

```
inline: invoke raised NotImplementedError; latest checkpoint status=:running; shared token cancelled=false reason=nil
threads: invoke raised NotImplementedError; latest checkpoint status=:running; shared token cancelled=true reason="pool_worker_failure"
```

**Why it matters.** Two separate harms.

First, the missing failure record. One thread's turn hits code that forgot to implement a method. The graph
raises the raw `NotImplementedError` instead of returning a failed result. The worker's per-thread guard only
catches `StandardError` (`gems/tamoz-agent/lib/tamoz/agent/worker.rb:282-297`: `rescue StandardError => error` /
`handle_thread_failure(entry, error)`), so the error passes it, passes `pool.map`, and leaves the worker's `run`
loop (`worker.rb:90-124` has no rescue around `poll_once`). One broken node in one user's turn ends the worker
for everyone, and the thread's stored checkpoint still says `running`, so the next worker picks the same turn up
and can hit the same error again. With a `StandardError` the same bug would have been one failed turn with a
checkpoint that names the node. This part is from reading the worker; I did not run it.

Second, the cancelled token (threads mode only). Any caller that passes its own token into a graph or a pool, and
shares that token with other work, has that other work cancelled with the reason `pool_worker_failure`. The
worker does exactly this with its stop token when its concurrency is above 1. Inline mode does not cancel
anything. The two modes should not differ in what they do to a token they were lent.

**Deep dive.** The `rescue Exception` in `work_loop` is right to exist: a worker thread must report why it died or
the coordinator would wait for ever. The questionable step is cancelling a token the pool does not own. The pool
only needs the *other workers of this map* to stop taking jobs, and it already has a private way to do that:
`close_work` (`thread_run.rb:89-91`). The coordinator sees the `:fatal` entry on its next drain
(`thread_run.rb:107`) and returns at once, so the token cancel adds nothing the pool needs.

`FatalRuntimeFailure` errors (lost lease, store failure) take a different route: they are `StandardError`s, are
returned as `TaskResult::Fatal`, and `SuperstepResults#record_result` re-raises them
(`superstep_results.rb:54-55`). That route does not touch the token. So the token cancel only ever fires for the
non-standard errors, which are the ones least likely to be deliberate.

One more place cancels a caller-supplied token for a local reason: a stream consumer that leaves early.
`gems/tamoz-graph/lib/tamoz/graph/lifecycle_executor.rb:146-152` gives the sink the caller's own token
(`cancellation = context&.cancellation || CancellationToken.new`), and `StreamSink#close` cancels it
(`stream_sink.rb:119`). So leaving `stream.each` early, while a node is still running, cancels a token the caller passed in, and with
it everything else that shares the token. Confirmed by reproduction (a graph with one 0.3-second node, a context
built with `cancellation: shared`, and `stream.each { |p| break if p.type.to_s == "task_start" }`):

```
after `stream.each { break }`: caller's token cancelled=true reason="consumer_closed"
```

There is no parent-and-child link between tokens in the cancellation
gem, so "cancel just this run" and "cancel everything" cannot be told apart today. The small fix is for the stream
to make its own token and cancel it from the caller's token with `on_cancel`, never the other way round.

**Recommended fix (least machinery).** Two small changes:

1. `thread_run.rb:63`: replace `@token.cancel!('pool_worker_failure')` with `close_work`. Siblings finish their
   current job, take no new one, and `map` re-raises the fatal error as it does today.
2. `base.rb:45`: also rescue `ScriptError` (the family of `NotImplementedError` and `LoadError`) and return
   `failed_result`. A missing method in a node is an ordinary node failure and deserves a failed checkpoint that
   names the node. Leave `NoMemoryError`, `SystemExit`, `Interrupt` and `SignalException` alone.

**How to prove the fix.** The script above as a test: assert that both modes return a `RunResult` with
`failed?`, that the error's original class is `NotImplementedError`, and that `shared.cancelled?` is false.

---

### 4. A time budget that runs out is "failed for good" or "cancelled" depending on where it is noticed

**What is wrong.** A context can carry a deadline. `Context#check!` raises `Tamoz::TimeoutError` when it has
passed. If the executor notices between steps, the run ends as `cancelled` and nothing is stored. If a node (or a
child graph inside a node) notices, the error is caught by the pool as an ordinary failure and the run is stored
as `failed`, with the durable request marked not retryable.

**Evidence.**

`gems/tamoz-graph/lib/tamoz/graph/executor.rb:42-43` (between steps):

```ruby
rescue CancelledError, TimeoutError
  cancelled(current)
```

`gems/tamoz-concurrency/lib/tamoz/pool/base.rb:45-46` (inside a node; `TimeoutError` and `CancelledError` are
`StandardError`s):

```ruby
rescue StandardError => e
  return failed_result(index, e)
```

`gems/tamoz-graph/lib/tamoz/graph/execution_checkpoints.rb:53-55`:

```ruby
request_transition: terminal_request_transition(
  execution, checkpoint, action: :failed, graph_status: :failed, retryable: false
)
```

`gems/tamoz-graph/lib/tamoz/graph/subgraph_runtime.rb:66-72` makes a parent node raise it whenever a child ended
as cancelled because of the deadline:

```ruby
def raise_child_failure!(child, result, context)
  if result.failed?
    raise(result.errors.first || failed_child_error(child))
  end
  context.check!
  raise CancelledError, "subgraph execution was cancelled"
end
```

Reproduction:

```ruby
require "tamoz/core"; require "tamoz/cancellation"; require "tamoz/concurrency"; require "tamoz/graph"
clock = Struct.new(:t) { def now = t }.new(0.0)
g = Tamoz.graph(name: "deadline", version: "1") do
  state :n, default: 0
  node(:slow, implementation_name: "deadline.slow", version: "1") do |_s, context|
    context.clock.t = 100.0   # time passes inside the node
    context.check!
    { n: 1 }
  end
  edge Tamoz::START, :slow
  edge :slow, Tamoz::END
end.compile(checkpointer: Tamoz::Graph::MemoryCheckpointer.new)
ctx = Tamoz::Context.new(run_id: "r", execution_id: "e1", request_id: "r1", deadline: 10.0, clock: clock)
r = g.invoke({}, thread: "t", request_id: "r1", execution_id: "e1", concurrency: :inline, context: ctx)
puts "deadline hit inside node: status=#{r.status} errors=#{r.errors.map { |e| e.original.class }.inspect}"
ctx2 = Tamoz::Context.new(run_id: "r", execution_id: "e2", request_id: "r2", deadline: 10.0, clock: clock)
r2 = g.invoke({}, thread: "t2", request_id: "r2", execution_id: "e2", concurrency: :inline, context: ctx2)
puts "deadline hit between steps: status=#{r2.status}"
```

```
deadline hit inside node: status=failed errors=[Tamoz::TimeoutError]
deadline hit between steps: status=cancelled
```

The child-graph case, also run today (a child with two nodes; the first one uses up the time; the parent node is
`{ |_s, c| { n: child.call({}, c).fetch(:n) } }`):

```
child ran out of time between its steps: parent status=failed errors=[Tamoz::TimeoutError] stored=:failed
```

**Why it matters.** Any graph with a child graph is exposed: the child's executor notices the deadline between
its own steps and returns `cancelled`; the parent node then raises `TimeoutError` through `raise_child_failure!`;
the parent is stored as failed and its request as not retryable. A turn that only ran out of time, and could
simply be continued, is closed as a failure. The cancel-token case does not have this problem, because
`executor.rb:31` checks `context.cancelled?` after the step; there is no matching check for the deadline.

**Deep dive.** `executor.rb:31` reads `return cancelled(current) if step.cancelled || context.cancelled?`.
`Context#cancelled?` (`context.rb:94-96`) only looks at the token. `Context#expired?` is the deadline. The two are
joined in `check!` but not in this line. So a node error that was caused by the token is thrown away in favour of
"cancelled", while the same error caused by the deadline is kept and stored.

**Recommended fix (least machinery).** One condition at `executor.rb:31`:

```ruby
return cancelled(current) if step.cancelled || context.cancelled? || context.expired?
```

This treats "the budget is gone" the same way wherever it is noticed. No change to the pool. One known cost: a
node that failed for a real reason in the same step as the budget ran out is reported as cancelled and will run
again on continue. That is already how the cancel-token case behaves today.

**How to prove the fix.** The script above as a test asserting `r.status == :cancelled` for the first run and that
the latest stored checkpoint is not `failed`. A second test with a child graph: the child's node advances the
fake clock past the deadline; assert the parent result is `cancelled`.

---

### 5. `thread.join rescue Exception` does not rescue `Exception`

**What is wrong.** The line means "join; if a `StandardError` is raised, evaluate to the constant `Exception`".
A rescue modifier only ever catches `StandardError`. The word after `rescue` is the fallback value, not the class
to catch. So when a child thread dies with a non-standard error, the `join` raises at once and the remaining
children are neither waited for nor stopped. The comment above the method promises the opposite.

**Evidence.** `gems/tamoz-graph/lib/tamoz/graph/subgraph_runtime.rb:25-27` and `:37`:

```ruby
# ... Every child finishes before the first failure (in input order)
# is raised on the caller's thread: a sibling left running would race the recovery of the failed node.
...
threads.each { |thread| thread.join rescue Exception } # rubocop:disable Style/RescueModifier -- joined only; value re-raises below
```

Reproduction (plain Ruby, same shape):

```ruby
log = []
threads = [
  Thread.new { Thread.current.report_on_exception = false; raise NotImplementedError, "boom" },
  Thread.new { Thread.current.report_on_exception = false; sleep 0.3; log << :sibling_done }
]
begin
  threads.each { |thread| thread.join rescue Exception }
  threads.map(&:value)
rescue Exception => e
  puts "raised #{e.class}; sibling finished before raise? #{log.include?(:sibling_done)}; sibling alive=#{threads[1].alive?}"
end
```

```
raised NotImplementedError; sibling finished before raise? false; sibling alive=true
```

**Why it matters.** This is exactly the race the comment says must not happen: the parent node has already failed
and may be retried while a sibling child is still writing checkpoints under the same parent task. It needs a
non-standard error in a child, which is the same family as finding 3, so it is uncommon but real.

**Recommended fix.** Replace the modifier with a block that states the class:

```ruby
threads.each do |thread|
  thread.join
rescue Exception # rubocop:disable Lint/RescueException -- joined only; value re-raises below
  nil
end
```

If finding 3's fix (rescue `ScriptError` in the pool) is taken, also consider using the parent's pool instead of
raw threads here, which removes this code. That is a bigger change; the three-line fix above is enough.

**How to prove the fix.** Extend `test_call_many_waits_for_every_child_before_raising_the_first_failure` in
`test/graph_subgraph_fanout_test.rb` with a child that raises `NotImplementedError` for label "a"; assert the
`finished` queue holds "b" and "c" when `invoke` returns or raises. It fails today.

---

### 6. The pool wakes about 770 times a second while it waits

**What is wrong.** The thread that called `map` waits for results in a loop that sleeps for one millisecond,
checks a queue, checks the token, and asks every worker if it is alive.

**Evidence.** `gems/tamoz-concurrency/lib/tamoz/pool.rb:8`: `POLL_INTERVAL_SECONDS = 0.001`.
`gems/tamoz-concurrency/lib/tamoz/pool/thread_run.rb:103-115`:

```ruby
loop do
  fatal = drain_results
  return [fatal, deadline] if fatal || @collected.length >= @values.length

  cancelled = @token.cancelled?
  deadline ||= Clock.monotonic.now + @limits.cancellation_grace if cancelled
  return [nil, deadline] if stop_waiting?(cancelled, deadline)

  sleep(POLL_INTERVAL_SECONDS)
end
```

`drain_results` (`:128-141`) uses `@results.pop(true)` and a rescued `ThreadError` as its "queue is empty" signal,
so every one of those wake-ups also raises and rescues an exception.

**Why it matters.** A node is mostly one model call of 5 to 60 seconds. For a 30-second call that is about 23,000
wake-ups (at the measured rate below), each with a raised-and-rescued `ThreadError`, a mutex take on the token and
a liveness sweep,
per running graph step, to learn something a blocking wait would learn at once. With several threads advancing at
the same time this is steady background load on the global interpreter lock that the model-call threads also need.
Measured on this Mac by counting calls to `sleep` inside `ThreadRun` during `pool.map([1]) { sleep 2 }`:
1,548 wake-ups in 2.01 seconds (a 1 ms sleep takes about 1.3 ms here). I did not measure the processor time
this costs, only the count.

**Recommended fix.** Ruby 3.3 (the pinned version) has `Queue#pop(timeout:)`. Block on the results queue, and wake
it on cancel by pushing a marker from the `on_cancel` callback that already exists at `thread_run.rb:22`:

```ruby
subscription = @token.on_cancel { close_work; @results << [:wake] }
...
entry = @results.pop(timeout: remaining_or_a_coarse_tick)
```

A coarse tick (for example 0.25 s) is still needed to notice "all workers died without a result". This removes
the constant, the non-blocking pop, and the rescue used as control flow.

**How to prove the fix.** A test that stubs nothing: run `pool.map([1]) { sleep 0.2 }` with a clock or a counter
around `Kernel#sleep` in `ThreadRun` and assert fewer than 10 wake-ups. Today it is about 150.

---

### 7. Internal graph classes are public, and privacy is bypassed with `__send__`

**What is wrong.** The published surface for the graph gem in `docs/public-api.json` has 27 entries. A script that
loads the four gems and lists every constant that is not marked private finds 14 more graph classes that any
caller can reach: `CheckpointCodec`, `DurableRequestExecution`, `DurableRequestExecutor`, `DurableRunner`,
`ExecutionSupport`, `ForkExecutor`, `InitialCheckpointBuilder`, `LifecycleExecutor`, `RequestStaleness`,
`ResumeAnswers`, `RunCoordinator`, `StateOperations`, `StreamEmitter`, `WriterRunExecutor` (plus the records
`EffectAttempt`, `EffectDecision`, `EffectRecord`, `RequestRecord`). Their siblings (`Executor`, `TaskExecution`,
`SubgraphRuntime`, `StateManager`, `SuperstepResults`) are correctly marked `private_constant`.

In the other direction, methods that `Compiled` marks private are called from these collaborators through
`__send__`: 50 call sites in 11 files.

**Evidence.** Count per file (`grep -c "__send__" gems/tamoz-graph/lib/tamoz/graph/*.rb`):
`lifecycle_executor.rb` 10, `durable_request_executor.rb` 9, `run_coordinator.rb` 7, `subgraph_runtime.rb` 6,
`fork_executor.rb` 4, `state_operations.rb` 4, `writer_run_executor.rb` 4, `execution_support.rb` 2,
`request_staleness.rb` 2, `durable_runner.rb` 1, `stream_emitter.rb` 1.

Example, `gems/tamoz-graph/lib/tamoz/graph/fork_executor.rb:40-41`, `:69`, `:157-158`, `:166`:

```ruby
compiled.__send__(:continue_with_writer, thread: request.thread_id, ...)
compiled.__send__(:compatible!, source)
context = compiled.__send__(:build_context, execution.context, ...)
compiled.__send__(:bind_writer_context, context, execution.writer)
```

The same trick for constants, 8 places, for example `gems/tamoz-graph/lib/tamoz/reducers.rb:10`:

```ruby
name: Graph.const_get(:Identifier, false).string(name, name: "reducer name"),
```

Who uses the 18 names outside the graph gem (from `grep` over `gems/` and `test/`):

- No user outside the graph gem at all, in code or tests: `ExecutionSupport`, `ForkExecutor`,
  `InitialCheckpointBuilder`, `LifecycleExecutor`, `RequestStaleness`, `ResumeAnswers`, `RunCoordinator`,
  `StateOperations`, `WriterRunExecutor`. Used by one test file only: `DurableRequestExecution`,
  `DurableRequestExecutor`, `DurableRunner`.
- Used by other gems although they are not in the published surface: `CheckpointCodec`
  (`gems/tamoz-sqlite/lib/tamoz/sqlite/checkpoint_store.rb:15`), `StreamEmitter`
  (`gems/tamoz-agent-cli/lib/tamoz/agent/cli_turn_stream.rb:38`), `EffectDecision`, `EffectRecord`,
  `EffectAttempt` (`gems/tamoz-agent/lib/tamoz/agent/runtime/effects_journal.rb:19-21` and four files in
  `gems/tamoz-sqlite`), `RequestRecord` (`gems/tamoz-sqlite/lib/tamoz/sqlite/checkpoint_wire.rb:106`).

So the manifest is wrong in both directions: twelve names are open that nobody needs, and six names are real
cross-gem interface that the manifest does not list.

**Why it matters.** The privacy markers no longer say what is safe to change. `Compiled#compatible!` is "private"
but has callers in five files; renaming it breaks them with a `NoMethodError` at run time that no reader of
`compiled.rb` would predict. And the 18 public internals can be picked up by another gem by accident, which is the
kind of cross-gem reach the gem-boundary rule (ADR-052) is there to stop. The enola map and the public-API check
cannot help, since both trust the markers.

There is also plain weight here: six classes share the job of "start, continue, resume, retry or fork a run"
(`RunCoordinator`, `WriterRunExecutor`, `DurableRequestExecutor`, `DurableRunner`, `LifecycleExecutor`,
`ForkExecutor`, about 1,000 lines), and each reaches back into `Compiled` for the same four or five helpers. I did
not read all six end to end, so I only flag the shape; I do not claim which of them can be merged.

**Recommended fix (two cheap steps, then a decision).**

1. Add `private_constant` for the twelve classes nobody outside uses, at the bottom of their files, as their
   siblings already do. The one test file that names three of them will show up at once. Add the six names other
   gems really use to `docs/public-api.json` (this is a cross-gem interface, so the owner should agree first).
2. Most of the `__send__` targets are not real logic on `Compiled`. They are eleven one-line private forwarders
   at `gems/tamoz-graph/lib/tamoz/graph/compiled.rb:247-257`, for example
   `def compatible!(...) = ExecutionSupport.new(self).compatible!(...)`. So a collaborator does
   `compiled.__send__(:compatible!, x)` to reach `ExecutionSupport.new(compiled).compatible!(x)`. Have the
   collaborators hold an `ExecutionSupport` and call it directly, then delete the eleven forwarders. The same
   goes for the eight `*_at` and `*_with_writer` forwarders at `compiled.rb:210-217`. What is left
   (`with_checkpointer`, `resume_answers`) can be made a normal internal method. This is a net deletion.
3. Whether the six run classes should become fewer is a design question for a future plan, not for this change.

**How to prove the fix.** A test in the style of `test/memory_boundary_test.rb`: load the gem, walk
`Tamoz::Graph.constants(false)`, and assert the set equals the graph entries of `docs/public-api.json`. It fails
today with the 18 names above. A second assertion: `grep` finds no `__send__(` under `gems/tamoz-graph/lib`.

---

### 8. Four error classes are outside the `Tamoz::Error` family

**What is wrong.** `ConfigurationError`, `GraphDefinitionError`, `InvalidUpdateError` (with its children
`UnsupportedValueError`, `SensitiveValueError`, `StateLimitError`) and `RecursionLimitError` inherit from
`StandardError` directly and mix in `Error::Metadata`. Everything else inherits from `Tamoz::Error`.

**Evidence.** `gems/tamoz-core/lib/tamoz/error.rb:223`, `:232`, `:241`, `:265`:

```ruby
class ConfigurationError < StandardError
  ...
  include Error::Metadata
end
```

**Why it matters.** `rescue Tamoz::Error` reads as "anything Tamoz raises" but misses a state value that is too
big (`StateLimitError`) and a graph that looped past its step limit (`RecursionLimitError`). Both happen at run
time from model-driven input, not only from programmer mistakes. A caller that wants them has to know the list.
This may be deliberate (keeping "your code is wrong" errors apart from "the run went wrong" errors). If so, it is
not written down in the file.

**Recommended fix.** Either make the four inherit from `Tamoz::Error` (the `Metadata` include then becomes
unneeded, which is less code), or add one comment line at `error.rb:223` saying why they stay outside. I lean to
the first for `InvalidUpdateError` and `RecursionLimitError`, since they are run-time outcomes. Owner's call.

**How to prove the fix.** A test that every error class defined in `error.rb` is a `Tamoz::Error`, or matches a
short named allow-list.

---

### 9. A cancel callback that raises is swallowed without a trace

**What is wrong.** `CancellationToken#cancel!` calls each registered callback and discards any `StandardError`.

**Evidence.** `gems/tamoz-cancellation/lib/tamoz/cancellation_token.rb:68-72` and `:124-128`:

```ruby
callbacks.each do |callback|
  callback.call(safe_reason)
rescue StandardError
  nil
end
```

**Why it matters.** The three callbacks in the code base close a work queue (`thread_run.rb:22`), close a stream
(`stream_sink.rb:37`) and wake a waiting caller (`race.rb:18`). If one of them ever fails, the thing it was meant
to stop keeps waiting and there is no log line, no instrument event, nothing. Isolating callbacks from each other
is right; hiding the failure is not.

**Recommended fix.** Keep the isolation, report the failure: in both rescue blocks call the configured notifier
(`Tamoz.configuration.notifier`, already used by `Context`) with the error class. The cancellation gem already
depends on `tamoz-core` for `SafeText` and `Clock`, so no new dependency.

**How to prove the fix.** A test with a recording notifier: register a callback that raises, cancel, assert one
event with the error class was recorded and that a second callback still ran.

---

### 10. "Legacy" constants in the published surface

**What is wrong.** `Tamoz::Core::LEGACY_SKILL_EPOCH` and `Tamoz::Core::LEGACY_PROFILE_ID` are listed in
`docs/public-api.json` under `tamoz-core`. Their comments say they exist for sessions that predate a feature.

**Evidence.** `gems/tamoz-core/lib/tamoz/core.rb:11-22`:

```ruby
# P16: pre-P9 sessions carry no skill catalog. "none" is the epoch of a session
# that had no skills ... so an old session and a new skill-free session resume identically
LEGACY_SKILL_EPOCH = "none"

# DR-5 RC3: the session-record sentinel for sessions that predate trusted profiles.
LEGACY_PROFILE_ID = "legacy"
```

They are live, not leftovers. `gems/tamoz-agent-session/lib/tamoz/agent/session_records.rb:462-473` fills them in
when it loads an old session record:

```ruby
# ... RECORD_VERSION stays 1: defaults are filled at
# load time, so no migration is needed and old sessions still resume.
LEGACY_SESSION_DEFAULT_FIELDS = [
  ["profile_id", LEGACY_PROFILE_ID],
  ["profile_digest", LEGACY_PROFILE_DIGEST],
  ["skill_epoch", Tamoz::Core::LEGACY_SKILL_EPOCH],
```

**Why it matters.** The owner rule "no backward compatibility before 1.0" (ADR-059) says no readers for old rows.
A sentinel for "sessions that predate trusted profiles" is such a reader, and it is about to be frozen into the
1.0 public surface (the repo is at 1.0.0.rc.1). `LEGACY_SKILL_EPOCH` may only be badly named (it is also the value
for "a session with no skills"); `LEGACY_PROFILE_ID` reads as a real old-data path.

**Recommended fix.** Before 1.0: rename `LEGACY_SKILL_EPOCH` to say what it is (for example `NO_SKILLS_EPOCH`),
and ask the owner whether the load-time defaults in `session_records.rb` are still wanted. Under the stated rule
they are not: a session record without a profile id should be rejected, and the constant, its reservation in the
profile validator and the default table can all be deleted. The table itself belongs to the session gem's auditor;
I only read the lines quoted above.

**How to prove the fix.** `grep -rn "LEGACY_" gems/*/lib` returns nothing, and the public-API check passes with
the two entries removed.

---

### 11. Smaller items

- **Event stream reads shared fields without its lock after a timed-out join.**
  `gems/tamoz-concurrency/lib/tamoz/concurrency/event_stream.rb:88-97`: when the runner thread outlives the join
  grace, `join!` sets `@error ||= PoolWorkerError...` on the consumer thread while the runner thread can still
  assign `@result` or `@error` (`:78-80`). The thread is then left running with no handle the caller can check.
  The message also says "graph stream coordinator" inside the generic concurrency gem. Low: needs a runner that
  ignores cancellation for over a second. Fix: assign both fields under `@mutex`. Confirmed by reading.
- **In-memory checkpointer re-runs finished siblings after a cancel.** When one task of a parallel step is
  cancelled, the executor returns without storing a checkpoint (`executor.rb:31`). The in-memory writer's
  `append_writes` stores nothing (`memory_checkpointer/writer.rb:77` returns `:ephemeral`), so the siblings that
  did finish run again on continue. The in-memory checkpointer says `durable? = false`, so this is within its
  contract, but tests that use it cannot see the "do not run a finished node twice" behaviour of the SQLite
  writer. Confirmed by reading for the in-memory side; I did not read the SQLite writer.
- **`union` reducer is quadratic.** `gems/tamoz-graph/lib/tamoz/reducers.rb:51-53` uses `result.include?(entry)`
  per entry. For a channel that grows to thousands of entries each step re-scans all of them. `Array#uniq` (or
  `|`) gives the same order-keeping result in linear time and is less code.
- **Channel lookup scans every channel for every key.** `gems/tamoz-graph/lib/tamoz/graph/state_manager.rb:128-134`
  builds `channels.keys.select { |name| name.to_s == text }` for each key of each update. A frozen
  `{name.to_s => name}` map built once in the constructor is simpler and removes the scan.
- **The in-memory checkpointer never forgets an address.**
  `gems/tamoz-graph/lib/tamoz/graph/memory_checkpointer.rb:44-47` keeps one lock per thread-and-namespace pair for
  ever, and `:137-144` refuses new pairs after 10,000. Every child-graph call makes a new pair (the namespace holds
  the parent task id and the call index, `subgraph_runtime.rb:118-127`). A long-lived process on this checkpointer
  therefore stops accepting new work with `StateLimitError` after 10,000 child calls or threads in total. It is
  the non-durable test double, so this is Low, but the README should say it is not for long-lived use.
- **Abandoned thread in `Cancellation.race`.** `gems/tamoz-cancellation/lib/tamoz/cancellation/race.rb:10-26`:
  on cancel the block's thread is left to finish by itself, as the comment says. The block is usually a network
  call, so it holds a socket until the provider answers. This is documented and I would leave it; I list it so
  that the owner knows a stopped turn can still have one live HTTP call behind it.

### 12. A step that cannot be merged leaves the thread "running" for ever and re-runs its nodes

(Numbered 12 because it was found last. By importance it belongs with findings 1 to 3.)

**What is wrong.** After the nodes of a step finish, the executor checks the size of their results, orders them,
merges them into the state and plans the next step. Any of these can raise: two nodes wrote the same value
without a reducer, a reducer failed, the results together pass the size cap, a route is invalid. The executor
catches only "cancelled" and "timed out". Everything else leaves `invoke` as a raw exception and no checkpoint is
written. The stored checkpoint still says `running`. `continue` then runs every node of that step again and hits
the same error. `retry_failed` refuses, because the checkpoint is not `failed`. No public call except a fork moves
the thread forward.

**Evidence.** `gems/tamoz-graph/lib/tamoz/graph/executor.rb:30-43`:

```ruby
step = execute_step(current, execution)
return cancelled(current) if step.cancelled || context.cancelled?

enforce_pending_limit!(step.successes)
terminal = terminal_result(current, step, execution)
return terminal if terminal

ordered = ordered_outcomes(current, step)
current = advance_checkpoint(current, step, ordered, execution)
...
rescue CancelledError, TimeoutError
  cancelled(current)
```

`gems/tamoz-graph/lib/tamoz/graph/state_manager.rb:102-104` (raised from `advance_checkpoint`):

```ruby
raise InvalidUpdateError,
      "conflicting writes to #{name} from #{writers.fetch(name).sort.join(", ")}"
```

Reproduction 1, two parallel nodes write the same plain value:

```ruby
require "tamoz/core"; require "tamoz/cancellation"; require "tamoz/concurrency"; require "tamoz/graph"
runs = Hash.new(0)
cp = Tamoz::Graph::MemoryCheckpointer.new
g = Tamoz.graph(name: "conflict", version: "1") do
  state :winner, default: ""
  node(:left, implementation_name: "conflict.left", version: "1") { |_s, _c| runs[:left] += 1; { winner: "left" } }
  node(:right, implementation_name: "conflict.right", version: "1") { |_s, _c| runs[:right] += 1; { winner: "right" } }
  edge Tamoz::START, :left
  edge Tamoz::START, :right
  edge :left, Tamoz::END
  edge :right, Tamoz::END
end.compile(checkpointer: cp)
g.invoke({}, thread: "t", request_id: "r1", execution_id: "e1", concurrency: :inline) rescue puts "invoke raised #{$!.class}: #{$!.message}"
puts "stored status=#{cp.latest(thread_id: 't', namespace: []).status.inspect} node runs=#{runs.inspect}"
%i[continue retry_failed].each do |op|
  g.public_send(op, thread: "t", request_id: "r2", concurrency: :inline) rescue puts "#{op} raised #{$!.class}: #{$!.message[0, 90]}"
end
puts "stored status=#{cp.latest(thread_id: 't', namespace: []).status.inspect} node runs=#{runs.inspect}"
```

Output (the two long digests are shortened here):

```
invoke raised Tamoz::InvalidUpdateError: conflicting writes to winner from sha256:4bd97e9c...6311b6, sha256:d372bbe3...c4aed3
stored status=:running node runs={:left=>1, :right=>1}
continue raised Tamoz::InvalidUpdateError: conflicting writes to winner from sha256:4bd97e9c...
retry_failed raised Tamoz::StaleRequestError: latest checkpoint is not failed
stored status=:running node runs={:left=>2, :right=>2}
```

Reproduction 2, a run-time cause with no programming mistake: five parallel nodes each append a 900 KB note. Each
update is valid by itself; together they pass the 4 MiB cap (`executor.rb:140-148`).

```
attempt 0 (invoke) raised Tamoz::StateLimitError: pending outcomes use 4501706 bytes; limit is 4194304
  stored status=:running total node runs=5
attempt 1 (continue) raised Tamoz::StateLimitError: pending outcomes use 4501706 bytes; limit is 4194304
  stored status=:running total node runs=10
```

**Why it matters.** The node bodies are model calls and tool calls. Each blind `continue` pays for all of them
again and can repeat their side effects, and it can never succeed. The record is also untrue: the thread shows
`running` when it is in fact dead. The agent worker softens this for its own use: its per-thread guard catches
`StandardError` and marks the request failed (`gems/tamoz-agent/lib/tamoz/agent/worker.rb:295-297`, `:365-384`),
but the graph checkpoint under it still says `running`, and any other user of the graph gem gets the bare loop
shown above. With the in-memory checkpointer the nodes are re-run each time; with the SQLite writer the stored
pending results may be reused instead (not checked), but the merge would then fail the same way without end.

A smaller point in the same message: "conflicting writes to winner from sha256:4bd9..., sha256:d372..." names two
task digests. The reader needs the two node names.

**Deep dive.** A node's own failure has a complete path: the pool returns `Failed`, `terminal_result` stores a
`failed` checkpoint with the reason and keeps the sibling results as pending, and `retry_failed` picks it up.
The checks between "nodes finished" and "checkpoint stored" have no such path. They were written as guards
(`enforce_*!`, `validate_outcome!`) and their errors were left to fly. `CheckpointConflictError` from
`validate_outcome!` should keep flying: it marks a coordination fault. The update and size errors are different:
they are a verdict on this step's results and they will be the same on every re-run.

**Recommended fix (least machinery).** In `Executor#run`, wrap lines 33 to 38 and turn an `InvalidUpdateError`
(which includes `StateLimitError`) into the failure path that already exists:

```ruby
# sketch, inside the loop body where `step` is in scope
rescue InvalidUpdateError => e
  error = NodeError.new(e.message, graph_name: compiled.name, node: nil, task_id: nil, attempt_id: nil, original: e)
  failed = @checkpoints.append_failed_checkpoint(current, step.with(successes: {}.freeze), execution, errors: [error])
  return RunResult.new(status: :failed, snapshot: compiled.snapshot(failed), interrupts: [].freeze, errors: [error].freeze)
```

This is a sketch: I did not check that `NodeError` accepts a nil node. In plain words: build one `NodeError` that
wraps the error, and call the existing
`ExecutionCheckpoints#append_failed_checkpoint` with empty pending results (they are the thing that could not be
merged, and may be the thing that is too big). The thread is then stored as `failed` with a reason,
`retry_failed` works, and `continue` no longer re-runs anything blindly. No new class. Also put the node names in
the "conflicting writes" message: `group_writes` (`state_manager.rb:108-118`) can carry `outcome.node` beside
the task id.

**How to prove the fix.** Reproduction 1 as a test: assert `invoke` returns a result with `failed?`, the stored
checkpoint status is `:failed`, the failure text names `left` and `right`, and a following `continue` does not
increase `runs`. It fails today on every assertion.

---

## What is good here

- No use of Ruby's unsafe `Timeout.timeout` anywhere in the four gems. Waits use a monotonic clock and a
  condition variable with a deadline (`cancellation_token.rb:84-97`, `drain.rb:53-64`).
- The cancellation token runs callbacks outside its lock, removes them on unsubscribe, bounds their number, and
  calls a late callback at once if the token is already cancelled. I looked for a missed-cancel window between
  `register_callback` and `cancel!` and did not find one. All three real subscribers unsubscribe in an `ensure`
  or on close.
- `StreamSink` holds its emit lock across a blocking push on purpose (to keep sequence order), and a cancel closes
  the queue, which wakes the blocked pusher. I could not build a deadlock from the two locks: the order is always
  emit lock then state lock.
- Value objects are frozen at construction: `Context` freezes itself, `Immutable.copy` deep-copies and freezes with
  depth, size and cycle limits, and the executor's step records are `Data` objects. I found no mutable value
  object that should be frozen.
- The executor's step logic is careful about identity: a result is only accepted if its task id, attempt id and
  base checkpoint match (`executor.rb:118-127`), and results that succeeded in a failed step are kept as pending
  so they are not run again.
- `Tamoz.instrument` (`gems/tamoz-core/lib/tamoz/instrumentation.rb:35-67`) guards against a notifier that runs
  the block twice, never runs it, or raises: the application block still runs exactly once and its own error wins.
- The user-stop rule (a user's stop ends the turn and never aborts the graph, ADR-057) is respected by these
  gems: `Cancellation::Stops` is a separate registry and the graph context's token is not involved.

## Not checked (be honest)

- I did not read these graph files end to end: `writer_run_executor.rb`,
  `durable_request_executor.rb`, `durable_runner.rb`, `lifecycle_executor.rb`, `state_operations.rb`,
  `checkpoint_codec.rb`, `checkpoint_values.rb`, `checkpoint_outcomes.rb`, `checkpoint_progress.rb`,
  `checkpoint_frontier.rb`, `checkpoint_routes.rb`, `route_planner.rb`, `compiler.rb`, `builder.rb`,
  `resume_answers.rb`, `request_staleness.rb`. Resume, retry and fork
  correctness, routing, and cycle detection at compile time are therefore not audited.
- Most of `tamoz-core` was not read: the circuit classes (`circuit/*.rb`, about 1,100 lines), the canonical JSON
  writer and scanner (`core/jcs/*.rb`), the state codec, the capability registry, `atomic_file.rb`,
  `file_lock.rb`, `attachment_spool.rb`. Of `instrumentation.rb` I read lines 14 to 67 only.
- `Concurrency::Drain` was read but I did not test its subclasses, which live in other gems.
- I did not run any existing test file, and did not run the worker. The claim in finding 3 that a
  non-standard error leaves the worker's run loop comes from reading `worker.rb`, not from a run. I also did not
  check whether a layer between the node and the pool (for example the effect journal) already turns such errors
  into standard ones for tool calls.
- I did not check whether today's delegated child agents can pause (finding 1), nor how the SQLite writer behaves
  when a late "stuck" worker writes after its run was reported cancelled (finding 2).
- Wake-up cost in finding 6 is counted from the constant, not measured.
