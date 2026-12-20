# Stream worker and voice — deep audit, 2026-12-19

Second-wave audit. It covers the part the first wave said it did not read: the Ruby worker that
serves episodes to the separate Go stream service, and the voice (talk) gem's inbox and audio code.

The Go service is not in this repository. Every statement about "what the stream does with this"
is a guess and is marked as one.

Time box: about 15 minutes of reading, three small reproductions for finding 1, one helper call
for finding 4, and one script that compared the generated remote-call stubs with their definition. Depth is uneven; see
"Not checked" at the end.

## What I read (files and how much of each)

| File | How much |
|---|---|
| `AGENTS.md` (owner rules) | all |
| `docs/audits/deep-audit-2026-12-19/05-comms-stream-scheduler.md` | the "what I read" and summary tables |
| `gems/tamoz-stream/lib/tamoz/stream/situation_request.rb` (1,058 lines) | about 60%: the outline of every method, then the request checks (lines 95-360), the runner's main path (381-565), decision and verification (595-665), the artifact and digest code (681-800), the tool host wiring (808-935). Not read: lines 203-253 in detail, 565-594, 667-680, and the model-event projection (937-1058) |
| `gems/tamoz-stream/lib/tamoz/stream/episode_worker.rb` | all |
| `gems/tamoz-stream/lib/tamoz/stream/capability_host.rb` (the fixed list of read-only tools an episode may call) | all |
| `gems/tamoz-stream/lib/tamoz/stream/approval_relay.rb` | all |
| `gems/tamoz-stream/lib/tamoz/stream/situation_snapshot.rb` | all |
| `gems/tamoz-stream/lib/tamoz/stream/durable_terminal.rb` | all |
| `gems/tamoz-stream/lib/tamoz/stream/episode_stream.rb` | the method list and lines 100-130 |
| `gems/tamoz-stream/lib/tamoz/stream/evidence_client.rb` | lines 46-52, 105-107, 128-135 only |
| `gems/tamoz-stream/lib/tamoz/stream/decision_builder.rb`, `live_learning_handlers.rb`, `draft_runner.rb` | searches only |
| `gems/tamoz-sqlite/lib/tamoz/sqlite/verification_store.rb` | `open`, `open_values`, `equivalent_open?`, `canonical_episode` |
| `bin/tamoz-stream-worker` | lines 100-175 |
| `bin/tamoz-stream-subscriber` | searches only |
| `gems/tamoz-talk/lib/tamoz/talk/inbox.rb`, `wav.rb`, `api.rb`, `normalizer.rb`, `channel.rb`, `transport.rb`, `speaker.rb` | all |
| `gems/tamoz-talk/lib/tamoz/talk/hub.rb` | lines 36-126 |
| `test/stream_situation_request_test.rb` | lines 195-255 (the redelivery tests) |
| The decision record "the talk channel is a browser surface whose voice is presentation" (ADR-061) | searched for the speech rules |

## Summary table

| # | Title | Severity | Confidence | Effort |
|---|---|---|---|---|
| 1 | The same episode sent again one second later fails, after its decision was already put on the stream | High | confirmed by reproduction (end to end, and at the store) | S |
| 2 | The episode's time budget is checked for size and then ignored; an episode with no deadline has no time limit | Medium | confirmed by reading | S |
| 3 | The objective text is used before its fingerprint is checked; the check runs after the model was paid for | Medium | confirmed by reading | S |
| 4 | Raw internal error text is sent on the wire to the stream, with no limit on length | Low | confirmed by reading (and one helper call run) | S |
| 5 | The worker dials whatever evidence address the request names, unencrypted, and sends the access token there | Medium | confirmed by reading (the code); suspected (that it can be abused) | S |
| 6 | Nothing reaches the stream until the whole episode is over; the "streaming" call sends one burst at the end | Low | confirmed by reading | M |
| 7 | Code with no caller in this repository: the approval answer path and four tool-host methods | Low | confirmed by reading | S |
| 8 | Voice: three small items (speech thread never stopped, paid speech can be re-requested, same id with different audio) | Low | confirmed by reading / suspected | S |

Three methods were named as "test-only" in the task. Result:

- `ApprovalRelay#submit_decision`: **confirmed**. No caller outside tests. See finding 7.
- `EpisodeCapabilityHost#permitted?`: **confirmed**. Its only caller is `test/stream_episode_capability_host_test.rb:40`.
- `EpisodeWorker#draft_playbook_rule`: **refuted**. It is the handler for a remote call. The generated
  service file declares it (`gems/tamoz-stream/lib/tamoz/stream/gen/runtime-v1_services_pb.rb:33`,
  `rpc :DraftPlaybookRule, ...`) and the gRPC library calls the method by name. It is switched on by
  the worker's `--draft-model-policy` option (`bin/tamoz-stream-worker:50` and the
  `worker.bind_draft_runner(...)` block near line 150).

## Findings

### 1. The same episode sent again one second later fails, after its decision was already put on the stream

**What is wrong.** When an episode produces a decision with a risky intent, the worker writes a
"waiting for the outcome" row (a verification row). The row's content includes the wall-clock time
of *this* run. If the stream sends the same episode attempt again (after a dropped connection, for
example), the worker rebuilds the content with a *new* time, the store sees "same key, different
content", and raises. By then the decision event is already in the outgoing list. The stream
receives: decision, then an error note, then a "failed" ending.

**Evidence.**

`gems/tamoz-stream/lib/tamoz/stream/situation_request.rb:625-634`:

```ruby
def episode_content_for(envelope:, snapshot:, entity:, decision:, digest:)
  {
    session_id: envelope.episode_id,
    ...
    plan_digest: digest,
    completed_at: Time.now.to_i,
```

`gems/tamoz-sqlite/lib/tamoz/sqlite/verification_store.rb:36-41` and `:233-240`:

```ruby
existing = find_in_transaction(tx, values.fetch(:tenant_id), values.fetch(:intent_id))
if existing
  next self if equivalent_open?(existing, values)
  raise VerificationError, "conflicting duplicate verification #{intent_id}"
...
Tamoz::Core.jcs(row.episode) == values.fetch(:episode_json)
```

The order of work, `situation_request.rb:556-559` and `:603`:

```ruby
def record_produced_decision(envelope:, stream:, snapshot:, terminal_state:)
  decision, digest = translate_decision(stream, envelope, terminal_state)   # appends the decision event
  open_verifications(envelope, snapshot, decision, digest)                  # can raise
```

and the catch-all at `:413-414` then adds a "failed" ending to the same list:

```ruby
rescue StandardError => error
  stream = fail_stream(stream, wire_request, error, code: wire_code_for(error))
```

**Reproduction 1 (the store).** A throwaway script opened the same verification three times against
a real SQLite store: same key and same content; then again; then again with `completed_at` one
second later. Output:

```
first open ok
same-second redelivery ok
one-second-later redelivery RAISED Tamoz::Stream::VerificationStore::VerificationError: conflicting duplicate verification intent.e1.a1.1.notify
```

**Reproduction 2 (the wire).** A second script built an episode event list of "started, decision,
error note, failed ending" and passed it through the worker's own stream check
(`EpisodeWorker#validate_stream`, `episode_worker.rb:190-214`). It passed:

```
other -> decision -> other -> terminal TERMINAL_STATUS_FAILED
```

So the worker's own contract check does not stop a decision followed by a failure.

**Reproduction 3 (end to end).** A scratch test reused the helpers of
`test/stream_situation_request_test.rb` (`with_fixture_endpoint`, `runner_with_verification_store`,
the same request as `test_produced_consequential_intent_opens_an_awaiting_verification`). It ran the
same request twice through the real runner, 1.2 seconds apart, with a real SQLite verification
store. Output:

```
FIRST : decision -> terminal=TERMINAL_STATUS_PRODUCED/
SECOND: decision -> diagnostic(stream_verification: conflicting duplicate verification intent.ep-probe.at-1.1.start_aerator) -> terminal=TERMINAL_STATUS_FAILED/stream_verification
ROWS  : 1
```

The model fixture here is the test double, which is fine: this is plumbing, not a claim about how
the agent reasons.

**Why the existing test misses it.** `test_the_runner_delivers_durably_and_redelivery_is_idempotent`
(`test/stream_situation_request_test.rb:230-248`) sends the same request twice and expects a
"produced" ending both times. It passes for two reasons: both deliveries run inside the same
second, and its runner has no verification store. The production worker does have one
(`bin/tamoz-stream-worker:142`, `verification_store: checkpointer.bind_verification_store`).

**Why it matters.** A concrete story: the stream sends an episode. The worker finishes the model
work and stores the result. The connection drops before the stream reads the ending. The stream
dials again and sends the same attempt (same episode, attempt and lease number). The model is not
called again, which is right. But the finishing code runs again, a few seconds later, and now the
answer is "decision ... failed, code `stream_verification`". A good, already-paid-for decision is
reported as a failure. What the stream does with "decision then failed" I cannot see (Go code).
In the best case it throws the decision away and retries with a new lease number, which costs a
second model run. In the worst case it acts on the decision and also records a failure.

Only intents above the lowest risk class are affected (`situation_request.rb:649`,
`return if intent.fetch("risk_class", "R0").to_s.upcase == "R0"`). Those are the ones that matter most.

**Deep dive.** The row key is tenant + intent id. The intent id is built from the episode, attempt
and lease number (`decision_builder.rb:293`), so a true redelivery lands on the same key. That part
is right: the key comes from the request. The mistake is that the *content* compared for "is this the
same open?" carries a value taken from the clock at finishing time. The owner rule for effects says
"key identity on the request, never the answer"; a clock read at replay time breaks the same idea.

**Recommended fix (two small changes, same seam: `EpisodeRunner#record_produced_decision`).**

1. Remove `completed_at: Time.now.to_i` from `episode_content_for`, or take the time from the stored
   result (the checkpoint) so a replay computes the same value. The store already stamps its own
   `opened_at`.
2. Open the verification rows *before* putting the decision on the stream. Then a failure can never
   follow an emitted decision.

No new mechanism is needed.

**How to prove the fix.** Copy the redelivery test, use `runner_with_verification_store` (already in
that test file, line 153) with a decision that has a risky intent, and move the clock forward by two
seconds between the two `runner.run` calls (stub `Time.now`). Today the second run ends "failed";
after the fix it ends "produced" and the store still holds one row.

### 2. The episode's time budget is checked for size and then ignored; an episode with no deadline has no time limit

**What is wrong.** The request carries two time limits: a deadline (a point in time) and a budget
field named wall time (a length of time). For an episode, the wall time is only compared against a
maximum. It is never used to stop anything. The deadline is used, but it is optional, and without
it the episode has no time limit at all.

**Evidence.** The only use of the wall time for episodes, `situation_request.rb:302-305`:

```ruby
if budget.wall_time&.seconds && budget.wall_time.seconds > BudgetLimits::MAX_WALL_TIME_SECONDS
  raise EpisodeRequestInvalidError,
        "wall_time exceeds the worker maximum of #{BudgetLimits::MAX_WALL_TIME_SECONDS}s"
```

The budget passed on to the agent (`budget_hash`, lines 107-121) lists eight limits. Wall time is
not one of them. A search for `wall_time` across all gems finds it only in the stream gem.

The deadline, `situation_request.rb:502` and `:793-794`:

```ruby
deadline: monotonic_deadline(wire_request.deadline),
...
def monotonic_deadline(wire_timestamp)
  return nil unless wire_timestamp
```

The request checks (`validate!`, lines 172-188) have no "deadline is required" step.

The sister path does it right. The rule-drafting call turns the wall time into a deadline,
`draft_runner.rb:58-65`:

```ruby
deadline: deadline(request.budget&.wall_time), ...
Process.clock_gettime(Process::CLOCK_MONOTONIC) + wall_time.seconds + (wall_time.nanos / 1e9)
```

**Why it matters.** A stream configuration that sets "wall time 60 seconds" and leaves the deadline
empty gets an episode that can run as long as the model calls take. The worker accepted the 60 and
so looks like it honours it. If the Go side always sets a deadline, this is only a misleading field.
I cannot see the Go side.

**Deep dive.** The monotonic conversion at lines 793-798 is correct (wall time minus the offset
between the wall clock and the steady clock). The gap is only in which inputs feed it.

**Recommended fix.** In `EpisodeRunner#build_context`, use the earlier of the two: the wire deadline
and "now + wall time". If both are missing, refuse the request in `EpisodeRequestEnvelope#validate!`.
That is one `min` and one check. Do not add a default.

**How to prove the fix.** A unit test that builds a context from a request with wall time 5 seconds
and no deadline, and asserts `context.deadline` is about five seconds ahead. Today it is `nil`.

### 3. The objective text is used before its fingerprint is checked; the check runs after the model was paid for

**What is wrong.** The decision record on domain data (ADR-058) says a caller's domain arrives in
the episode request and Tamoz reasons from that alone. Each piece arrives with a fingerprint
(a SHA-256 digest). Most pieces are checked before use. The objective is not. Its only check sits
in the code that keeps copies of the inputs, which runs after the model turn, and only when an
artifact store is wired.

**Evidence.** The check, `situation_request.rb:768-783`:

```ruby
def verify_manifest_digest!(name, wire_digest, bytes)
  expected = case name
             when "tool_catalog", "decision_schema"
               "sha256:#{Digest::SHA256.hexdigest(bytes)}"
             when "objective"
               Tamoz::Core.digest("situation-runtime/objective/v1\n", {"text" => bytes})
             else
               return
             end
```

Its only caller chain is `retain_manifest_document!` ← `retain_manifest_documents!` ←
`retain_manifest_artifacts`, called at line 549, after the turn:

```ruby
retain_manifest_artifacts(envelope, terminal_state) if @artifact_store
```

The objective is used to build the model's frame at
`gems/tamoz-agent-kernel/lib/tamoz/agent/episode_nodes.rb:323`
(`verified_diagnosis_catalog(wire), wire.fetch("objective", "")`), and the frame builder writes it
straight into the prompt (`episode_frame_builder.rb:131`, `lines << "OBJECTIVE: "`). A search for `objective_sha256`
across every gem finds it only in `situation_request.rb`. So nothing checks it before the model call.

For contrast, the other inputs are checked before use:

- the snapshot: `ReceivedSnapshot.verify` at admission (`situation_request.rb:455-459`);
- the tool list: `validate_tool_catalog!` at admission (lines 190-201);
- the intent list and the diagnosis list: `episode_nodes.rb:696-702`;
- the prompt: `episode_frame_builder.rb:70` (`verify_prompt!`).

**Why it matters.** Two failure stories. (a) The objective and its fingerprint disagree (a stream
bug, or a half-applied configuration change). The worker runs the full model turn on an objective
nobody signed off, spends the budget, and only then fails the episode with
`manifest_digest_mismatch/objective`. (b) Someone starts a runner without an artifact store (the
constructor allows `artifact_store: nil`, line 386). Then the mismatch is never noticed and a
decision goes out.

The `else return` branch also means "diagnosis_catalog" and "prompt" pass through this function
unchecked. That is fine today because the agent gem checks both earlier. It is easy to misread as
"all five are verified here".

A small waste on the same path: the tool list is hashed at admission and hashed again here.

**Recommended fix.** Move the objective check into `EpisodeRequestEnvelope#validate!`, next to
`validate_tool_catalog!`, so every fingerprint is checked at the door. Then `verify_manifest_digest!`
has nothing left to do for inputs that were already checked and can be deleted. Less code, earlier
failure.

**How to prove the fix.** A test that sends a request whose objective text does not match
`objective_sha256`, with a model double that counts calls. Today the model is called once and the
episode fails at the end. After the fix the model is called zero times.

### 4. Raw internal error text is sent on the wire to the stream, with no limit on length

**What is wrong.** The runner catches every error and turns it into a "failed" ending. The error
note it sends to the stream carries the raw exception message, for any kind of error, with no
length limit. The log line written two lines later passes the same message through a helper that
at least fixes the encoding, strips control characters and cuts the length. The wire gets less care
than the local log.

**Evidence.** `situation_request.rb:413-414` and `:432-437`:

```ruby
rescue StandardError => error
  stream = fail_stream(stream, wire_request, error, code: wire_code_for(error))
...
def fail_stream(stream, wire_request, error, code:)
  stream ||= EpisodeStream.new(identity_for(wire_request))
  stream.diagnostic(code:, message: error.message)
  stream.terminal(:TERMINAL_STATUS_FAILED, reason_code: code)
  log_ended(wire_request, :TERMINAL_STATUS_FAILED, "#{code}: #{Tamoz::Error.disclosable_message(error.message, fallback: code)}")
```

`EpisodeStream#diagnostic` (`episode_stream.rb:103-108`) copies `message` into the event unchanged.

The same gem states the stricter rule elsewhere, `capability_host.rb:106-110`:

```ruby
# A wrapped adapter failure discloses only the class — the message is
# adapter-internal (URLs, provider bodies) and must not flow into the
# disclosable ToolError surface.
```

**A correction to my own first draft.** I first wrote that the log line is "cleaned" and the fix is
to use the same helper on the wire. I then ran the helper:
`Tamoz::Error.disclosable_message('key not found: "secret-thing"', fallback: "internal_error")`
returns the text unchanged. The helper (`gems/tamoz-core/lib/tamoz/error.rb:64-72`) only repairs
encoding, removes control characters and cuts the length. It does not hide content. So it is a
partial fix only.

**Why it matters.** `rescue StandardError` takes in everything: a missing-key error (the message
names the key), a database error (the message can carry SQL and file paths), a network error (the
message can carry an address). All of it goes into a stream event that the Go service stores. Two
more effects of the missing limits: a message with broken encoding cannot be put into the event
(the protobuf library refuses it), so the error escapes the handler and the call dies with no
ending at all; and a message over 1 MB is refused by the worker's own event size check
(`episode_worker.rb:207-210`), with the same result. Both are rare.

Any plain Ruby bug is also reported as an ordinary episode failure with the code `internal_error`
(`wire_code_for`, lines 449-453), so a programming mistake looks the same as a bad episode.

**Recommended fix.** In `fail_stream`: for an error that has no category of its own (the
`internal_error` branch), send only the class name, as the tool host already does. For the gem's
own typed errors, send the message through `Tamoz::Error.disclosable_message` so it is bounded and
well-formed. Two lines, no new mechanism.

**How to prove the fix.** A test whose runner raises `KeyError, "key not found: secret-thing"` inside
the turn; assert the diagnostic event's message does not contain `secret-thing`. It does today.

### 5. The worker dials whatever evidence address the request names, unencrypted, and sends the access token there

**What is wrong.** The address of the evidence service comes from the episode request. The worker
opens a plain (not encrypted) connection to it and sends the request's access token. There is no
list of allowed addresses on the worker side.

**Evidence.** `situation_request.rb:863-866`:

```ruby
EvidenceClient.new(
  endpoint: wire_request.evidence_tools_endpoint,
  capability_token: wire_request.capability_token,
```

`evidence_client.rb:130-134`:

```ruby
def build_stub(endpoint)
  Agenticstream::Runtime::V1::EvidenceTools::Stub.new(
    endpoint, :this_channel_is_insecure,
```

The only check on the address is that it is not empty (`evidence_client.rb:105-107`).

**Why it matters.** In the normal setup the stream reaches the worker over a local socket, so the
request is trusted and this is harmless. The first-wave report (its finding 6) showed that the
worker's development port listens on every network interface with no login. In that mode, anyone
who can reach the port can make the worker connect to any address they choose, and can read what the
model does with the answers. Whether the token and address ever travel between machines in a real
deployment, I cannot see from this repository.

**Recommended fix.** The simplest: the worker takes the evidence address as a start-up option and
refuses a request that names a different one. If the address must stay per-request, accept only
local socket addresses. Fixing the first-wave finding 6 (bind to the local machine only) removes
most of the risk on its own.

**How to prove the fix.** A test that sends a request with an evidence address other than the
configured one and expects a refusal before any connection is made.

### 6. Nothing reaches the stream until the whole episode is over

**What is wrong.** The remote call is declared as a stream of events. The runner collects every
event in a list and hands the list over only after the turn has finished.

**Evidence.** `situation_request.rb:402-420`: all the work runs inside `begin ... ensure`, and only
then:

```ruby
stream.events.each { |event| yielder << event }
```

The "started" event is appended at line 485 (`stream.started`) but is sent with the rest. Model and
tool events are rebuilt from the stored result after the turn (`emit_model_events`,
`emit_tool_events`, lines 549-552).

**Why it matters.** During a multi-minute episode the stream sees silence. It cannot tell a working
episode from a hung worker. Any idle timeout on the Go side has to be longer than the longest
episode. This may be a deliberate choice: the model events are checked against the effect journal
before they are sent (`EpisodeModelEventProjection`, lines 937-1058), which needs the finished
record. If so, the cheap improvement is to send "started" at once and keep the rest as it is.

**Recommended fix.** Yield the "started" event (and the first budget event) as soon as they are
built; keep everything else. This is a design question for the owner, not a clear defect, so I
would write it into a future plan rather than change it now.

**How to prove the fix.** A test with a runner whose turn blocks on a queue; assert the first event
can be read from the enumerator before the queue is released.

### 7. Code with no caller in this repository

**What is wrong.** Owner rule: do not write code for a case that has never happened. These have
tests but no production caller.

| Code | Lines | Evidence |
|---|---|---|
| `ApprovalRelay#submit_decision` and its helpers (`assert_actionable!`, `assert_approver_not_relay!`, `assert_not_expired!`, `claim_nonce!`, `build_assertion`, `submit_assertion`, `idempotency_key`, `require_digest!`, `expiry_epoch`, `truncate_reason`) | `approval_relay.rb:119-130`, `161-229`, `296-335` | search for `submit_decision` in `gems/` and `bin/`: only the definition |
| `ApprovalRelay#escalate` and its three helpers | `approval_relay.rb:137-143`, `231-251` | search for `.escalate(`: nothing outside tests |
| `EpisodeCapabilityHost#permitted?`, `#names`, `#descriptors`, `#assert_permitted!` | `capability_host.rb:69-97` | only test callers; the live path is `#execute` |

Two more facts worth knowing:

- No code in this repository builds an `ApprovalRelay`. The feed reader loads one from a Ruby file
  the operator names on the command line (`bin/tamoz-stream-subscriber:29-58`,
  `require File.expand_path(options.fetch(:approval_relay))`, then `build_approval_relay(...)`).
  Only `deliver` and `withdraw` are then called (`live_learning_handlers.rb:137` and `:160`).
- So an approval question can be shown to a person, but nothing here sends the person's answer back
  to the stream. Roughly 150 lines of signing, single-use number and retry-key code guard a door
  that has no handle yet.

**Why it matters.** This is the most security-sensitive code in the gem (it signs "a human approved
this"). Untested-in-practice signing code is worse than no code, because a reader assumes it works.
It also means the "send twice on reconnect" question for approvals cannot be answered: there is no
sender to audit.

**Recommended fix.** Ask the owner: is the answer path planned soon? If yes, leave it and wire it.
If not, delete `submit_decision`, `escalate` and their helpers and put the design into a future
plan. Delete the four host methods now; their tests go with them.

**How to prove the fix.** After deletion, the remaining relay and host tests still pass, and a
search for the removed names returns nothing.

### 8. Voice: three small items

The voice gem is in good shape (see the next section). Three small things:

**8a. The speech thread is never stopped (confirmed by reading).**
`gems/tamoz-talk/lib/tamoz/talk/speaker.rb:50`:

```ruby
@mutex.synchronize { @prefetcher ||= Thread.new { loop { speech(@queue.pop) } } }
```

`Hub#stop` (`hub.rb:58-62`) stops the inbox, the event log and the server, not the speaker. Each
stop leaves one sleeping thread. The owner rule "stop every process you started" applies in
spirit. Fix: give `Speaker` a `stop` that closes the queue (`@queue.close` ends the `pop` loop) and
call it from `Hub#stop`.

**8b. Paid speech can be asked for again and again (confirmed by reading).**
`speaker.rb:9-10`: `MAX_CACHED = 32`, `MAX_TEXTS = 500`. The page route
`GET /v1/speech/<message id>` (`api.rb:38`, `:80-86`) makes one paid call for any of the last 500
spoken messages that is not among the 32 cached. A page that walks old messages in a loop pays each
time. Only someone holding the page token can do this, and the decision record on talk (ADR-061)
says speech out is presentation and is deliberately not journaled, so this is a cost note, not a
rule break. Fix, if wanted: cache by text fingerprint and raise the cache to match the text list.

**8c. Two recordings with the same id (suspected, a rare case).**
`inbox.rb:54-56` finds held audio by file id, and the file id is `talk-<update id>`
(`normalizer.rb:33`). `inbox.rb:69-72` treats "same update id, different content" as a new entry.
So two different recordings sent under one update id would both be answered with the *first*
recording's bytes. The page does not reuse ids, so this needs a broken or hostile page that already
holds the token. Per the owner's "no rare cases" rule I would not build anything; the cheap guard,
if ever wanted, is to refuse the second entry.

## What is good here (short)

- **A received recording is never written to disk by the voice gem.** A search of
  `gems/tamoz-talk/lib` for temp files and file writes finds none. Audio lives in memory, is capped
  at 8 MB in total (`inbox.rb:11`, `:76`) and 60 seconds each (`wav.rb:8`, `api.rb:57`), and is
  dropped when the gateway confirms the message (`inbox.rb:95-101`). This matches the rule that a
  received channel file is a temporary handoff (ADR-064). The gateway's own spool file is covered by
  the first-wave report, finding 5.
- **The audio parser cannot loop forever.** `wav.rb:29-37` always moves forward by at least 8 bytes,
  and a short or wrong header ends in a clean refusal.
- **Transcription is not in the voice gem.** The gem only hands bytes to the gateway
  (`transport.rb:19-25`). The decision record says the worker transcribes as a journaled effect; I
  did not trace that call (see "Not checked").
- **The episode request is checked at two layers.** The worker checks size (4 MB), kind, lease
  number and version before the runner sees it (`episode_worker.rb:151-175`). The runner checks the
  snapshot fingerprint and that the request's tenant, situation and version match the snapshot
  (`situation_request.rb:455-478`).
- **A canned test provider cannot serve a real request** (`episode_worker.rb:177-184`).
- **The tool host is tight.** Fixed name list, per-episode grant list, result size cap, and a
  stripped-down context so a tool cannot reach the effect journal (`capability_host.rb:165-212`).
- **Redelivery identity is right.** Request id = episode + attempt + lease number
  (`situation_request.rb:138-140`); intent ids carry the same three parts. Finding 1 is a bug in
  what is compared, not in the keys.
- **The approval relay refuses the relay as approver, refuses expired approvals, and bounds every
  field.** Good code; it just has no caller (finding 7).

## Not checked (be honest)

- **Proto stub drift: lightly checked only.** A throwaway script loaded the generated stubs and
  compared every message in `contracts/runtime-v1.proto` with the stub: 31 messages, field names and
  field numbers all equal, and the four remote calls (Handshake, Execute, DraftPlaybookRule, Call)
  are all present. Field *types* were not compared and the project's own drift check task was not
  run.
- **The contracts folder** (`notification-contract-v1.json`, the golden files, `schemas/`,
  `canonicalization-vectors.json`): not opened.
- **Lease loss during an episode.** The lease number is carried in the request id and to the
  evidence service. I found no worker-side check that the lease is still current while the episode
  runs; I assume the Go side refuses a stale answer. Not verified.
- **Cancel handling beyond the watcher.** I read the 0.1-second watcher thread
  (`situation_request.rb:914-927`) and it looks right. I did not trace how the token stops a model
  call in flight, or what ending a cancelled episode gets.
- **`situation_request.rb` lines 203-253, 565-594, 667-680 and 937-1058** (identity field checks,
  budget and tool events, the model-event projection): outlined, not read line by line.
- **Not read at all:** `decision_builder.rb` (339 lines), `verification_store.rb` in the stream gem
  (264), `reconsideration.rb`, `decision_node_builder.rb`, `outcome_subscriber.rb` beyond the first
  wave's part, `live_learning_handlers.rb`, `notification_contract.rb`, `artifact_store.rb`,
  `draft_runner.rb` (searches only), most of `evidence_client.rb`.
- **Duplication inside the 1,058-line file.** I did not do a line-level duplication pass. One clear
  item: the tool list is hashed twice (finding 3).
- **The transcription call path** in the worker (journaled or not): not traced. The decision record
  says it is journaled.
- **Voice:** `server.rb`, `http.rb` (first wave read them), `event_log.rb`, `setup.rb`, and all the
  browser files under `assets/`.
- **Whether the gateway drops a repeated voice message** when the page retries after a 20-second
  admission timeout (`inbox.rb:28-37`, `:85-93`). The inbox would hand the retry out a second time
  once the first was confirmed; I assume the gateway's own duplicate check catches it. Not verified.
- Everything on the Go side.
