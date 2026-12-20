# Tool servers, capabilities, skills and harness — deep audit, 2026-12-19

Second-wave audit. The first wave looked at these gems for security only. This report looks at whether they work
correctly and whether the design is simpler than it could be.

Words used here:

- **Tool server**: an external program that offers tools to the agent over the Model Context Protocol (MCP).
- **Circuit breaker**: the counter that stops calling a tool server after several failures in a row.
- **Effect journal**: the durable record of every outside call (decision record ADR-016).
- **Software kit**: the official Ruby `mcp` gem, version 1.1.0, which the client builds on.

## What I read (files and how much of each)

Time was short (about 15 minutes of reading and testing). I put the time into the tool-server client, because it
has the most moving parts. Skills, the child task record and most of the tools gem got little or none.

| File | How much |
|---|---|
| `AGENTS.md`, `.agent/rules/mcp.md`, `.agent/rules/subgraphs.md` | all |
| Summary tables of `04-security.md` and `10-architecture-and-gem-boundaries.md` | all |
| `gems/tamoz-mcp/lib/tamoz/mcp/supervisor.rb`, `circuit_supervision.rb` | all |
| `gems/tamoz-mcp/lib/tamoz/mcp/invocation.rb`, `invocation/{exchange,result,channel,transport_errors}.rb` | all |
| `gems/tamoz-mcp/lib/tamoz/mcp/catalog.rb`, `elicitation.rb` | all |
| `gems/tamoz-mcp/lib/tamoz/mcp/{budgets,server_config}.rb` | the parts found by search |
| `gems/tamoz-mcp/lib/tamoz/mcp/{http_supervisor,catalog_entries,canonical_json,bounded_text}.rb`, `elicitation/{fields,answers}.rb`, `invocation/arguments.rb` | not read |
| The software kit's `mcp-1.1.0/lib/mcp/client/stdio.rb` | the send, read, write and close methods |
| `gems/tamoz-agent-capabilities/lib/tamoz/agent/{mcp_source_builder,mcp_capability_source}.rb` | all |
| `gems/tamoz-agent-capabilities/lib/tamoz/agent/child_task_dispatcher.rb` | lines 1-175 |
| `gems/tamoz-agent-capabilities/lib/tamoz/agent/{child_task,capability_binding,probe_catalog,probe_source,governed_browser_source,mcp_catalog_store}.rb` | not read |
| `gems/tamoz-harness/lib/tamoz/harness/tool_calls.rb` | all |
| The rest of `gems/tamoz-harness` (prompt pack, persona, subagent roles) | not read |
| `gems/tamoz-tools/lib/tamoz/tools/local_dispatcher.rb` | all |
| The rest of `gems/tamoz-tools`, all of `gems/tamoz-skills` | not read |
| `gems/tamoz-agent-session/lib/tamoz/agent/session_work.rb` lines 185-235, `session_effects.rb` lines 318-352 | the call sites only |
| `gems/tamoz-agent/lib/tamoz/agent/worker_runtime.rb` | the rebuild method only (line 995) |

Six findings below (1, 2, 3, 5, 6 and the first half of 8) were proved by running the real code against a small
stand-in tool server or a bad input. The scratch scripts were deleted afterwards.

## Summary table

| # | Title | Severity | Confidence | Effort |
|---|---|---|---|---|
| 1 | A tool server that crashes once is never started again, and the circuit breaker then stays open until the worker is restarted | High | confirmed by reproduction | S |
| 2 | The output size limit is not a limit: many small blocks give 2 MB of text against a 64 KB limit, and "truncated" says false | Medium | confirmed by reproduction | S |
| 3 | The tool-call parser raises on three shapes of bad model output instead of telling the model | Medium | confirmed by reproduction (parser); one of the three is reachable from plain model text | S |
| 4 | The "pinned digest" check before each call compares the session's own copy with itself; the live server is never asked again | Medium | confirmed by reading | M |
| 5 | A dead server is reported to the model as "your arguments are wrong" | Medium | confirmed by reproduction | S |
| 6 | Cutting text at the byte limit cuts JSON and pictures in half | Low | confirmed by reproduction | S |
| 7 | The whole "answer the server's question and send the call again" path has no caller | Low | confirmed by reading | S |
| 8 | A failed restart leaves the server retired for good; each session build starts every server twice | Low | confirmed by reproduction (retired); confirmed by reading (double start) | S |
| 9 | Three limits in the server budget (calls at once, idle time, lifetime) are checked for shape but nothing enforces them | Low | confirmed by reading | S |

## Findings

### 1. A tool server that crashes once is never started again, and the circuit breaker stays open

**What is wrong.** When a tool server process dies, the client only starts a new one in two cases: the tool is on
the operator's "read-only" list, or the failure was a timeout. For any other tool a crash is recorded and nothing
else happens. The next call writes to a dead process and fails. After three failures the circuit breaker opens.
Nothing in the product ever closes it. The tools of that server are gone until the worker process is restarted.

**Evidence.**

`gems/tamoz-mcp/lib/tamoz/mcp/invocation/exchange.rb:45-51` — the only two places a restart happens:

```ruby
if retry_eligible?(attempts, max_attempts, descriptor, supervisor, e)   # read-only tools only (line 58)
  supervisor.restart
  ...
end
supervisor.restart if timed_out?(e) && !supervisor.open?
```

`gems/tamoz-mcp/lib/tamoz/mcp/invocation/channel.rb:51` — the next call thinks it is still connected, because the
software kit's "connected" flag is only cleared by `close`, not by the child dying:

```ruby
return if supervisor.connected?
```

`gems/tamoz-mcp/lib/tamoz/mcp/supervisor.rb:58-66` — a later success can never close an open breaker:

```ruby
def record_success
  @mutex.synchronize do
    unless @state == :open
```

`gems/tamoz-mcp/lib/tamoz/mcp/circuit_supervision.rb:95-96` — "Caller-initiated circuit reset ... Never called
automatically". A search of every gem's `lib` folder finds no caller of `reset` on a tool-server supervisor. The
only `circuit.open?` reader outside the client gem is the self-healing coordinator, which only escalates.

`gems/tamoz-agent-capabilities/lib/tamoz/agent/mcp_source_builder.rb:85` — the product builds the supervisor with
no durable store, so the state lives in memory:

```ruby
state.fetch(:supervisors)[snapshot.server_id] = Tamoz::Mcp::Supervisor.build(config)
```

`gems/tamoz-agent-capabilities/lib/tamoz/agent/mcp_source_builder.rb:247` — every tool is "unknown effects" unless
the operator lists it by name, so "no restart" is the default for most tools.

`gems/tamoz-agent/lib/tamoz/agent/worker_runtime.rb:995` — `retry_missing_mcp_servers` only rebuilds for servers
that were missing when the session was built. A server that was built and then died is not "missing".

Reproduction (real `Supervisor`, real `Invocation.call`, a 20-line stand-in server that exits on one call and
would answer every later call):

```
call 0 (healthy): succeeded "ok" state=ready
call 1 (server crashes once): AmbiguousOutcomeError ... state=degraded failures=1
call 2 (a fresh server would answer): ToolArgumentError: mcp_unavailable: ... failed before the request ... was sent | state=degraded failures=2
call 3 (a fresh server would answer): ToolArgumentError: mcp_unavailable: ...                                        | state=open failures=3
call 4 (a fresh server would answer): UnavailableError: ... circuit is open after 3 consecutive transport failures  | state=open
call 5 ... same, forever
```

**Why it matters.** This is the same class of outage as the one recorded in `.agent/rules/mcp.md` ("a server being
down costs a call, never a session"). A Telegram worker runs for days. One out-of-memory kill of one tool server at
3 a.m. removes that server's tools from every later conversation, with no log line that says "restart me". The
model sees the tools in its list and keeps being told they failed.

**Deep dive.** A crash while a call is in flight is correctly treated as "unknown outcome" for a tool that may
change things: the call must not be sent again. That part is right. The mistake is that "do not send this call
again" and "do not start the process again" are tied together in one branch. Starting a fresh process is always
safe: it sends nothing. On calls 2 and 3 the request never leaves the client (the write fails first), so there is
no doubt about effects at all, yet each one counts toward the breaker. The breaker then needs a manual reset, by
design, but no operator command or policy exists that performs it. The durable breaker store in the storage gem
(`gems/tamoz-sqlite/lib/tamoz/sqlite/circuit_store.rb`) is not wired in here, so the comment in `supervisor.rb`
about durable state describes a seam, not what runs.

**Recommended fix.** Two small changes, both in existing seams:

1. In `Channel#ensure_connected!`, treat a dead child as "not connected": if the supervisor was started but its
   process has exited, close it and start it again before the handshake. This restarts the process on the next
   call, and never re-sends the call that was in doubt.
2. Give the open breaker a way back that needs no new machinery: after a cool-down (the existing `max_backoff`),
   let the next call try one fresh start and handshake; success closes the breaker, failure keeps it open. If the
   owner wants reset to stay a human decision, then add the command that performs it. Today there is neither.

**How to prove the fix.** A test with the stand-in server above: call once, make the server exit during the second
call, assert the second call ends as "unknown outcome", then assert the third call succeeds and the state is
`:ready`. Today the third call fails and the fifth reports an open breaker.

### 2. The output size limit is not a limit

**What is wrong.** The result builder counts only the bytes of each block's own text against the limit. It then
builds the text the model reads by adding a label ("remote content from server X: ") in front of every block. The
label is not counted. There is no limit on the number of blocks. A server that returns many tiny blocks gets a
result many times larger than the limit, and the "truncated" flag stays false.

**Evidence.** `gems/tamoz-mcp/lib/tamoz/mcp/invocation/result.rb:73-80`:

```ruby
attribution = format(ATTRIBUTION_TEMPLATE, source_id)
texts.map { |text| "#{attribution}: #{text}" }.join("\n")
```

and `result.rb:88-89`, where the only stop is the byte count of the block bodies:

```ruby
content.each do |block|
  break if remaining <= 0
```

Reproduction (real `Result` class, default budgets, 60,000 blocks of one letter each):

```
budget max_output_bytes=65536 blocks=60000 text_bytes=2099999 truncated=false
```

That is 32 times the limit. The software kit accepts one response line of up to 4 MB, so such a response arrives.

**Why it matters.** The limit exists so that an untrusted server cannot flood the model's context or the journal.
A badly written server (one block per row of a query) does this by accident. I did not trace what the session does
with a 2 MB output after this point (see "Not checked").

**Deep dive.** `fit_to_budget` subtracts `text.bytesize` from `remaining`. A one-byte block costs one byte, so
65,536 such blocks fit. Each then gains about 34 bytes of label plus a newline. The structured part of the result
gets its own full budget on top (`result.rb:60-61`), so even without the label trick the true ceiling is twice the
stated one.

**Recommended fix.** Apply the limit once, at the end, to the text that is actually returned: build the labelled
text, then cut it to `max_output_bytes` and set `truncated`. Simpler still: put the label once at the top instead
of on every block.

**How to prove the fix.** A unit test that feeds 60,000 one-letter text blocks and asserts
`observation.text.bytesize <= budgets.max_output_bytes` and `observation.truncated == true`.

### 3. The tool-call parser raises on bad model output instead of telling the model

**What is wrong.** `Harness::ToolCalls.parse` is meant to turn every bad tool call into an error message the model
can read and fix. Three shapes escape it and raise instead: arguments that arrive as an object and not as text, a
call with a missing field, and a number too large to represent (this last one raises one line later, in the
caller). Two calls with the same id are also accepted without complaint.

**Evidence.** `gems/tamoz-harness/lib/tamoz/harness/tool_calls.rb:18-23` and `:30`:

```ruby
id = call.fetch('id')
name = call.fetch('name')
...
parse_one(id, name, call.fetch('arguments'), allowed)
...
arguments = raw.to_s.strip.empty? ? {} : JSON.parse(raw, allow_duplicate_key: false)
```

Reproduction against the real parser:

```
hash arguments:        RAISED TypeError: no implicit conversion of Hash into String
missing arguments key: RAISED KeyError: key not found: "arguments"
missing id:            RAISED KeyError: key not found: "id"
big number:            OK [["a", "read_file", {"n"=>Infinity}, nil]]
duplicate ids:         OK (both calls accepted with the same id)
nil id:                OK (accepted with id nil)
```

The "big number" case is the one that plain model text can reach: arguments of `{"n": 1e999}` parse to infinity,
the parser accepts them, and the very next line in the caller fails. `gems/tamoz-agent-session/lib/tamoz/agent/session_work.rb:211-212`:

```ruby
def pending_call(parsed)
  arguments = Tamoz::Core.jcs(parsed.arguments)
```

Confirmed: `Tamoz::Core.jcs({"n"=>Float::INFINITY})` raises `Tamoz::Core::JCS::Error: infinite is not representable`.

The cases that work are handled well: unknown tool, invalid JSON, a list instead of an object, duplicate keys,
nesting deeper than 100 and more than 8 calls each come back as a clear message.

**Why it matters.** An exception in the work step is not a message to the model. The model cannot repair what it
is not told. Depending on how the step's error is handled above, the turn fails or the step is retried with the
same model output (I did not trace this). Two calls with the same id are accepted; anything keyed by call id
downstream will then mix them up.

**Deep dive.** Whether a provider adapter can hand over arguments as an object, or leave out a key, depends on the
provider normalizers, which I did not read. If they always produce three string fields, the first three cases
cannot happen and need no code (owner rule: no rare cases). The infinity case and the duplicate-id case need no
such assumption: they arrive as ordinary strings.

**Recommended fix.** In `parse_one`, after parsing, reject non-finite numbers with the same kind of message as the
other cases (one line: try `Tamoz::Core.jcs(arguments)` there and turn its error into `Call#error`). In `parse`,
mark a repeated id as an error. Only if a provider is found that sends object arguments, accept a Hash as already
parsed.

**How to prove the fix.** Add to the harness tests: arguments `{"n": 1e999}` returns a call with `error` set and
does not raise; two calls with the same id return an error on the second.

### 4. The "pinned digest" check compares the session's copy with itself

**What is wrong.** Before each call the code checks that the tool's definition fingerprint matches "the pinned
catalog snapshot". Both sides of that comparison come from the same snapshot object held in memory. The live
server's tool list is read once, when the session is built, and never again: not after a restart, and not when the
session was planned from a stored catalog because the server was down.

**Evidence.** `gems/tamoz-mcp/lib/tamoz/mcp/invocation/channel.rb:11-12`:

```ruby
entry = snapshot.entries.find { |candidate| candidate.name == descriptor.name }
unless entry && entry.definition_digest == descriptor.definition_digest
```

The descriptor was built from that same entry (`mcp_source_builder.rb:93-97`), and the capability source already
ran the same comparison when it was constructed (`mcp_capability_source.rb:265`, `verify_descriptor_pinning!`). Both
objects are frozen. The check cannot fail in the product.

`channel.rb:50-64` — connecting does the handshake only. No tool list is requested, and the protocol version the
server answers with is not checked against the configured range (the catalog compile does check it,
`catalog.rb:126-127`).

`mcp_source_builder.rb:116-124` — when the server does not answer at build time, the session uses the catalog file
stored earlier, with only a warning.

**Why it matters.** Story: the operator lists `query` as read-only. The server is upgraded and `query` now accepts
a `write: true` field, or a tool keeps its name and changes meaning. The session keeps the old schema, the old
"read-only" class (which the approval engine auto-allows — first-wave security finding 3 — and which the client
re-sends on failure), and calls the new server. The comment at the top of `catalog.rb` says "a changed server can
only ever produce a candidate catalog", which reads as a guarantee that a change is noticed. It is not noticed.

**Deep dive.** Pinning protects the session's own view from changing under it. That works. What is missing is the
other half: noticing that the real server no longer matches the view. The cheapest moment to look is right after a
handshake, which happens once per process start, not once per call.

**Recommended fix.** In `Channel#ensure_connected!`, after the handshake, list the server's tools once, build the
entry for the tool being called with the existing `CatalogEntries` code, and compare its fingerprint with the
descriptor's. On a mismatch raise the existing `CatalogSnapshotUnavailableError` (no request sent). Check the
answered protocol version with the existing range check. Then delete the per-call self-comparison, or keep only
the one in the capability source.

**How to prove the fix.** A test with a stand-in server whose tool schema differs from the stored snapshot: the
call must raise `CatalogSnapshotUnavailableError` and the server must receive no `tools/call`. Today the call goes
through.

### 5. A dead server is reported to the model as "your arguments are wrong"

**What is wrong.** When a call fails before the request is written, the client raises its "tool argument error"
class. The capabilities gem maps that to the agent's own tool-argument error, which is the "fix your arguments and
try again" signal.

**Evidence.** `gems/tamoz-mcp/lib/tamoz/mcp/invocation/transport_errors.rb:62-64`:

```ruby
def pre_send_unavailable_error(descriptor, supervisor)
  ToolArgumentError.new(
    "#{UNAVAILABLE_PREFIX}: the MCP server #{descriptor.source_id} failed " \
```

`gems/tamoz-agent-capabilities/lib/tamoz/agent/mcp_source_builder.rb:175-176` maps it to
`Tamoz::Agent::ToolArgumentError`. The reproduction in finding 1 shows it: calls 2 and 3 raise `ToolArgumentError`
with the text "mcp_unavailable".

**Why it matters.** The model is invited to repair arguments that were fine. It spends its repair attempts, each
of which counts as another transport failure and pushes the breaker open (finding 1). The same file already has an
`UnavailableError` for the same situation on read-only tools and for the open breaker.

**Recommended fix.** Raise `UnavailableError` in `pre_send_unavailable_error`. It is already mapped to a plain
tool error. If the choice of class was deliberate (to make the failure "retryable"), the retry should come from the
restart in finding 1, not from the model.

**How to prove the fix.** In the test for finding 1, assert the class of the error for a call that fails before
sending.

### 6. Cutting text at the byte limit cuts JSON and pictures in half

**What is wrong.** A text block over the limit is cut at a byte position. Most tool servers return JSON as text,
so the model gets JSON that does not parse. A picture block's base64 data is cut the same way, which leaves a
picture that cannot be decoded.

**Evidence.** `gems/tamoz-mcp/lib/tamoz/mcp/invocation/result.rb:154-157` and `:131-134`:

```ruby
[truncate_bytes(text, remaining), 0, true]
...
data, remaining, truncated = fit_to_budget(data, remaining, truncated)
attributed['data'] = data
```

Reproduction: an 87,790-byte JSON list comes back as 65,536 bytes ending in `{"id":2`, with `truncated=true`;
`JSON.parse` fails on it.

**Why it matters.** The `truncated` flag is set and reaches the session payload (`session_effects.rb:341`), which
is good, and the planning context copies it on (`session_planning_context.rb:231`). I did not check how the flag is
worded in the text the model finally reads. If it is not plain there, the model reads a broken list as a complete
one. The structured part of a result is handled the right way: it is dropped whole, never cut.

**Recommended fix.** Keep the cut (it is simple) and append one fixed line of text such as
"[cut at 65536 bytes; the result is incomplete]" inside the budget, so the text itself says it is partial. Drop an
over-size picture whole, as is done for structured content.

**How to prove the fix.** A test that an over-size text result ends with the notice, and that an over-size picture
block has no `data`.

### 7. The "answer the server's question and send the call again" path has no caller

**What is wrong.** A tool server may ask the user a question in the middle of a call (the protocol calls this
elicitation). The client gem has code to build the question, check the answer, and send the call again with the
answer. The product never uses the second half.

**Evidence.** `gems/tamoz-agent-session/lib/tamoz/agent/session_effects.rb:346-352` turns every such question into
a hard stop:

```ruby
when :interrupt
  ...
  raise EffectUnknownError,
        "MCP capability needs operator input: #{safe_mcp_reason(result.interrupt)}"
```

A search of all gems' `lib` folders finds no caller of `Invocation.reissue` (`invocation.rb:94`) or
`Elicitation.answer` (`elicitation.rb:68`) and no caller that passes `headless:` or `url_policy:`. That leaves
`elicitation/answers.rb` (77 lines), `reissue`, `answer`, the denial value and the URL check with no reader, and
most of the field descriptions built in `elicitation/fields.rb` reduced to one line of reason text.

**Why it matters.** Good news first: a server question cannot block a turn forever. It ends the turn. The cost is
(a) roughly 200 lines kept alive only by tests, against the owner rule to defer what is not needed, and (b) the
stop is recorded as "effect unknown", although the server has just said it did nothing yet and is waiting. An
operator reading the journal sees an unknown outcome where there was none.

**Recommended fix.** Delete `reissue`, `Elicitation.answer`, `Answers`, the `headless:` and `url_policy:`
parameters, and move the design to a future plan beside the docs. Keep the short "server asked a question" stop.
Ask the owner whether that stop should be a plain refusal instead of "unknown".

**How to prove the fix.** The existing suite stays green after the deletion apart from the tests of the deleted
code; the architecture tool's dead-code report no longer lists these methods.

### 8. A failed restart leaves the server retired; each session build starts every server twice

**What is wrong.** Two small lifecycle points. The first was reproduced; the second is by reading.

- `gems/tamoz-mcp/lib/tamoz/mcp/circuit_supervision.rb:129-134`: `restart` calls `close`, which sets the
  "retired" flag (`supervisor.rb:228`), then `start`. If `start` raises (the program cannot be spawned at that
  moment, or a credential variable is no longer set), the flag stays set. Every later call is refused with
  "is retired" (`channel.rb:35-37`) and nothing clears it. The error from `start` also leaves the rescue block in
  `exchange.rb` as a protocol error, not as the transport failure that caused the restart.
- `gems/tamoz-mcp/lib/tamoz/mcp/catalog.rb:41-57` starts the server, lists its tools and closes it. The first real
  call then starts it again (`channel.rb:53`). Closing waits up to 2 seconds for a clean exit
  (`supervisor.rb:388`), and `restart` sleeps for the back-off while holding the one-call-at-a-time lock.

Reproduction of the first point (real supervisor, a tool on the read-only list, the server program moved away for
the moment of the restart and then put back):

```
call 0 (healthy, read-only tool): succeeded state=ready
call 1 (server crashes; program missing during the restart): ProtocolError: The MCP server process could not be spawned. | state=retired
call 2 (program is back): UnavailableError: mcp_unavailable: the MCP server demo is retired | state=retired
call 3, call 4: the same
```

A program that is missing for a moment is rare. A more likely trigger is the fork failing under memory pressure,
which is also when a server is most likely to have been killed. I rate it Low because of that rarity.

**Why it matters.** The first point is a second way for a server to be lost until the worker restarts. The second
doubles start-up cost for slow servers (a Node or Python server can take seconds to start) and is one more spawn
that can fail.

**Recommended fix.** In `restart`, clear the retired flag before `start` (or set it in `close` only when the close
was asked for from outside). For the double start, the simplest option is to leave it and note it; handing the
compile's live supervisor to the session is a larger change that belongs in a future plan.

**How to prove the fix.** A unit test with a supervisor whose `start` raises once during `restart`: the next call
must attempt a start again, not report "retired".

### 9. Three limits in the server budget are never enforced

**What is wrong.** The budget record for a tool server has nine fields. Three of them have no reader anywhere in
the gems: `max_concurrent` (default 4), `idle_timeout` (default 300 seconds) and `max_lifetime` (default 3600
seconds).

**Evidence.** `gems/tamoz-mcp/lib/tamoz/mcp/budgets.rb:9-11`:

```ruby
connect_timeout: 10.0, request_timeout: 30.0, max_concurrent: 4, idle_timeout: 300.0,
max_lifetime: 3600.0, stderr_bytes: 8 * 1024
```

A search of every gem's `lib` folder for the three names finds only this file. The supervisor allows exactly one
call at a time per server (`supervisor.rb:187`, `exclusively`), so "4 at once" is not what happens. No code stops a
server that has been idle for five minutes or alive for an hour.

**Why it matters.** An operator who reads the defaults believes an idle server is stopped after five minutes and
recycled every hour. In fact a started server lives as long as the worker. A server with a slow memory leak is
never recycled. The numbers are promises the code does not keep.

**Recommended fix.** Delete the three fields (owner rule: do not keep machinery that is not needed). If recycling
is wanted later, it goes into a future plan.

**How to prove the fix.** After deleting the fields the suite stays green apart from tests that only set them.

## What is good here (short)

- A call that may have changed something is never sent twice. The "was the request written?" flag
  (`supervisor.rb:178-184`) separates "nothing happened" from "unknown", and unknown is surfaced, not guessed.
- The effect identity is built from the tool id and the arguments only (`invocation.rb:112-118`), never from the
  answer, as the effect-journal rule (ADR-016) requires.
- A late answer cannot be matched to the wrong request: the software kit skips any line whose id is not the one it
  is waiting for, a timeout always replaces the process, and one lock allows one call per server at a time.
- A server that floods lines without an id cannot hang a call: an outer deadline wraps the whole read loop
  (`exchange.rb:66-70`), and the handshake has its own deadline.
- The child is started in its own process group, with no shell, and teardown signals the whole group, first
  politely and then by force. Error output is kept to a bounded tail with credential values removed.
- The tool-call parser gives the model clear messages for the common mistakes (unknown tool, bad JSON, a list for
  an object, duplicate keys, too many calls).
- Structured results over the limit are dropped whole, not cut.
- Child task requests are checked against the parent's own permissions and a depth and count budget before
  anything is stored (`child_task_dispatcher.rb`, `validate`).

## Not checked (be honest)

- **Skills** (`gems/tamoz-skills`): not read. The only fact I have is that the toolbox builds the skill catalog
  once when it is constructed (`gems/tamoz-tools/lib/tamoz/tools/toolbox.rb:67`), not per call. Selection,
  verification, stale or conflicting skills: not checked.
- **Harness** beyond the tool-call parser: prompt pack assembly, persona, subagent roles, loop policy: not read.
- **Tools gem** beyond the local dispatcher: toolbox, capability host, check runner: not read. I did not compare
  the local argument validator with the tool-server one for duplicated logic, beyond noting that the nesting limit
  of 100 is checked in both `mcp_capability_source.rb` and the client's `invocation.rb`.
- **Child tasks**: `child_task.rb` and the worker side were not read. A child that never finishes, lost results and
  recovery after a kill are not checked.
- **Capability binding, probe catalog, probe source, browser source**: not read.
- **The HTTP transport** (`http_supervisor.rb`): not read. Finding 1 was reproduced on the process transport only;
  the breaker and "never reset" parts apply to both, the "dead child" part does not.
- **Whether the whole tool call sits inside the effect journal**: I saw that the tool-server call is driven from
  the session's effect code and that the identity is request-based, but I did not trace `EffectDispatcher.run`
  around it end to end.
- **What the session does with an over-size output** (finding 2) and **whether the model is shown the
  `truncated` flag** (finding 6).
- **Which shapes provider adapters can pass to the tool-call parser** (finding 3, first three cases).
- Restart storms: with the default threshold of 3 the back-off before a restart is at most about 2 seconds and the
  breaker stops further restarts, so I saw no storm. I did not test it under load.
- No test file was run. No real model and no network were used.
