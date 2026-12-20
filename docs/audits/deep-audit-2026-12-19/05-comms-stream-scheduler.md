# Outside-world edges (channels, Telegram, voice, stream client, scheduler) — deep audit, 2026-12-19

This report covers the parts of Tamoz that talk to the outside world: the channel
gems, the Telegram gem, the voice ("talk") gem, the Ruby client of the Go stream
service, and the scheduler.

Nothing in the repo was changed. Reproductions were small throwaway scripts in the
scratch folder. No network call was made: the HTTP layer was replaced by a stand-in
object in every script.

## What I read (files and how much of each)

| File | How much |
|---|---|
| `AGENTS.md` (owner rules) | all |
| `gems/tamoz-telegram/lib/tamoz/telegram/client.rb`, `transport.rb`, `channel.rb`, `normalizer.rb`, `markup.rb` | all |
| `gems/tamoz-comms-gateway/lib/tamoz/comms/gateway.rb`, `delivery_drainer.rb`, `gateway_admission.rb`, `gateway_attachments.rb`, `gateway_callbacks.rb` | all |
| `gems/tamoz-comms/lib/tamoz/comms/admission.rb`, `inbound_envelope.rb` | all |
| `gems/tamoz-comms/lib/tamoz/comms/errors.rb`, `comms_store.rb`, `lifecycle.rb` | class list and searches only |
| `gems/tamoz-agent-cli/lib/tamoz/agent/cli_comms_loops.rb` (the code that runs and supervises the channel threads) | all |
| `gems/tamoz-agent-cli/lib/tamoz/agent/cli_child_processes.rb` (how `tamoz start` watches its child processes) | lines 52-92 |
| `gems/tamoz-core/lib/tamoz/core/attachment_spool.rb` (the temporary file store) | all |
| `gems/tamoz-agent-session/lib/tamoz/agent/work_attachment.rb`, and the opening part of `session_work.rb` | all / lines 25-50 |
| `gems/tamoz-talk/lib/tamoz/talk/server.rb`, `http.rb` | all |
| `gems/tamoz-stream/lib/tamoz/stream/sse_transport.rb`, `worker_server.rb`, `episode_stream.rb` | all |
| `bin/tamoz-stream-worker` | lines 120-175 and the option list |
| `bin/tamoz-stream-subscriber` | lines 70-100 (the loop that runs the feed reader) |
| `gems/tamoz-stream/lib/tamoz/stream/outcome_subscriber.rb` | lines 64-135 (one pass over the feed) |
| `.agent/rules/channels.md` | all |
| `gems/tamoz-scheduler/lib/tamoz/scheduler/fire_calendar.rb`, `occurrence_policy.rb` | all |
| `gems/tamoz-scheduler/lib/tamoz/scheduler/schedule.rb` | first 60 lines and the due-time methods |
| `gems/tamoz-sqlite/lib/tamoz/sqlite/schedule_store.rb` | lines 150-420 (the scan that fires schedules) |
| `gems/tamoz-sqlite/lib/tamoz/sqlite/comms_outbox.rb` | the expired-delivery cleanup only |
| `gems/tamoz-agent/lib/tamoz/agent/worker.rb` | lines 135-175 (the schedule scan call) |
| `scripts/start-tamoz-comms.sh` | all |
| Earlier audit: `docs/audits/functionality-audit-2026-09-15/analyses/F05-scheduler.md` | searched for the scheduler finding |
| `test/scheduler_due_occurrences_test.rb`, `test/sqlite_schedule_store_test.rb`, `test/comms_gateway_test.rb` | the parts that touch the findings |

See "Not checked" at the end for what I did not reach.

## Summary table

| # | Title | Severity | Confidence | Effort |
|---|---|---|---|---|
| 1 | A repeating schedule stops firing for good after its 50th run | Critical | confirmed by reproduction | S |
| 2 | One long message in Chinese, Japanese, Thai or Hindi from any Telegram user freezes the bot for everyone, silently | High | confirmed by reproduction | S |
| 3 | A normal network blip (no DNS, connection refused, TLS error) stops every channel and exits the process | High | confirmed by reproduction (client) and by reading (supervisor) | S |
| 4 | A reply that Telegram clearly refused is recorded as "maybe sent" and is lost without a word | High | confirmed by reproduction (client) and by reading (drainer) | S-M |
| 5 | A received file can stay on disk for 24 hours, or forever, on several paths | Medium | confirmed by reading | S |
| 6 | The stream worker's development port listens on every network interface with no login and no encryption | Medium | confirmed by reading | S |
| 7 | The stream notification feed never resets its reconnect wait; a stop signal can be ignored for 30 seconds after a re-sync | Low | confirmed by reading | S |
| 8 | One stalled send or "typing" signal can hold up every reply for 65 seconds | Low | confirmed by reading | S |
| 9 | The gateway says nothing when a pass fails; a stuck bot leaves no trace | Low | confirmed by reading | S |
| 10 | When the stream says "you are too slow", the feed reader reconnects at once, with no wait | Low | confirmed by reading | S |

---

## Findings

### 1. A repeating schedule stops firing for good after its 50th run

**What is wrong.** A repeating ("interval") schedule works out which run times are
due by counting forward from its start time. It keeps only the *oldest* `limit`
times. The scan passes `limit: @batch`, which is 50 by default. The scan never
moves the starting point forward. So after 50 runs, the list of due times is
always the same first 50, all of which already ran. Nothing new is ever fired.
There is no error and no log line.

**Evidence.**

`gems/tamoz-scheduler/lib/tamoz/scheduler/fire_calendar.rb:69-76`

```ruby
def due_interval_occurrences(now:, anchor:, limit:)
  ...
  (0...[((now - anchor) / duration) + 1, limit].min)
    .map { |ordinal| anchor + (ordinal * duration) }
end
```

`gems/tamoz-sqlite/lib/tamoz/sqlite/schedule_store.rb:240` — no starting point is passed, so it is always the schedule's start time:

```ruby
due = schedule.due_occurrences(now:, limit:)
```

`gems/tamoz-agent/lib/tamoz/agent/worker.rb:159-163` with `DEFAULT_BATCH = 50` at `worker.rb:41`:

```ruby
claimed = store.materialize_due(
  now: Time.now.to_i, owner: owner_id, lease_for: 60, limit: @batch,
```

Reproduction 1, the pure value (`ruby -Igems/tamoz-scheduler/lib -Igems/tamoz-core/lib`, hourly schedule, `limit: 10`):

```
after 9h:    latest due = +9h, materialize = ["+9h"], next_fire_at = +10h
after 10h:   latest due = +9h, materialize = ["+9h"], next_fire_at = +11h
after 48h:   latest due = +9h, materialize = ["+9h"], next_fire_at = +49h
after 1000h: latest due = +9h, materialize = ["+9h"], next_fire_at = +1001h
```

Reproduction 2, the real SQLite store, using the setup of `test/sqlite_schedule_store_test.rb`. One hourly schedule, one scan per hour for 71 hours, `limit: 50` like the worker, overlap allowed so that nothing else blocks it:

```
claims per hourly poll (71 polls, limit 50): 11111111111111111111111111111111111111111111111111000000000000000000000
total fired: 50; last hour that fired: 49
```

**Why it matters.** An owner sets "check the pond every hour". It works for two
days and two hours. Then it stops. `next_fire_at` still shows a time one hour
ahead, so the schedule looks healthy. A five-minute schedule dies after about four
hours. The "interval" kind is one of only two kinds the scheduler ships, so
this breaks the main use of the scheduler.

**Deep dive.** The method `due_occurrences` has an `anchor:` argument that would
let a caller slide the window. No caller uses it. The September audit
(`F05-scheduler.md`, the note called "materialize_due advances no calculation
state") saw this dead argument. It judged that "correctness is preserved"
because a run that already exists is skipped. That is true only for the first
`limit` runs. After that the window holds nothing new. So this is **still open
since the functionality audit of 2026-09-15, and worse than it was rated there**.

The existing test `test_due_occurrences_truncates_at_the_limit_keeping_the_oldest`
(`test/scheduler_due_occurrences_test.rb:56-63`) locks in "keep the oldest". Its
comment says a long outage must not let new runs starve old ones. That idea only
works if the starting point moves. No test runs a schedule past `limit` runs,
which is why the suite is green.

The same window feeds three other places with the default limit of 10:
`record_grant_denied` (`schedule_store.rb:387`), `record_scan_conflict`
(`:399`). After 10 runs they too only see the first 10 times, so their "skipped"
notes stop being written.

The default "missed run" rule (`:latest`) picks `due_instants.last`
(`occurrence_policy.rb:32`). It assumes the last item is the newest due time.
With the window pinned to the oldest times, that assumption is false.

**Recommended fix (simplest).** In `FireCalendar#due_interval_occurrences`, keep
the *newest* `limit` due times instead of the oldest: compute the last due
position, and start `limit - 1` positions before it (never below zero). This is a
pure change in one method, with no new state and no new query. `:latest` then
truly gets the latest. `:replay` replays the oldest of the recent window.

This reverses what one existing test asserts, so it needs the owner's yes. The
other choice is to use the existing `anchor:` argument: the store passes the
newest run time it has already recorded for this schedule revision. That keeps
"oldest first", but it adds a query and still has to walk through a long outage
50 rows at a time. I recommend the first choice: less machinery.

**How to prove the fix.** Add to `test/sqlite_schedule_store_test.rb`: one hourly
schedule, overlap allowed, scan once per hour for 71 hours with `limit: 50`,
assert 71 claims. Today it gives 50. Add to
`test/scheduler_due_occurrences_test.rb`: `due_occurrences(now: ANCHOR + 1000 * 3600, limit: 10).last == ANCHOR + 1000 * 3600`. Today it gives `ANCHOR + 9 * 3600`.

---

### 2. One long message in Chinese, Japanese, Thai or Hindi from any Telegram user freezes the bot for everyone, silently

**What is wrong.** Telegram allows a message of 4,096 characters. In Chinese,
Japanese, Korean, Thai or Hindi each character is 3 bytes, so a message can be
up to 12,288 bytes. Tamoz's inbound message shape refuses any text over 8,192
bytes by raising an error. That error is raised while the whole batch of updates
is being converted, before anyone checks who sent it. The gateway treats the
error as "temporary", does not move its read position, and reads the same batch
again. It fails again, forever. No later message from anyone is ever seen.
Nothing is logged.

**Evidence.**

`gems/tamoz-comms/lib/tamoz/comms/inbound_envelope.rb:29` and `:94`

```ruby
MAX_TEXT_BYTES = 8192
...
optional_string!(text, 'text', MAX_TEXT_BYTES)
```

`gems/tamoz-telegram/lib/tamoz/telegram/transport.rb:42-43` — one bad update fails the whole batch:

```ruby
result = @client.call('getUpdates', params, idempotent: true)
updates = result.map { |update| @normalizer.normalize(update).wire }
```

`gems/tamoz-comms-gateway/lib/tamoz/comms/gateway.rb:157-158` — the failure is called temporary, and the line that saves the read position (`:145`) is never reached:

```ruby
rescue Comms::TransientTransportError, Comms::CommsError
  :transient
```

Reproduction (stand-in HTTP client that returns two updates; the first is 3,000 Chinese characters from a stranger, the second is a normal message):

```
4096 Latin letters (4096 bytes): normalized
4096 Arabic letters (8192 bytes): normalized
4096 CJK characters (12288 bytes): Tamoz::Comms::ValidationError: text must be a bounded string
poll 1: Tamoz::Comms::ValidationError (text must be a bounded string) -> ... keeps offset 1, and never sees update 2
poll 2: Tamoz::Comms::ValidationError (text must be a bounded string) -> ...
poll 3: Tamoz::Comms::ValidationError (text must be a bounded string) -> ...
```

**Why it matters.** Anyone who knows the bot's name can do this, even a person
who is not on the allow-list, because the check of who may talk happens after
conversion. They paste 2,731 Chinese characters once. The bot goes silent for
the owner. Restarting does not help: Telegram keeps handing back the same
update until the read position moves past it (Telegram drops unread updates
only after about 24 hours). An honest user can trigger it too, by pasting a long
article in one of those languages.

**Deep dive.** The code already knows this danger. `normalizer.rb:146` says:
"Cut, never refused: one refused update would stop the whole poll", and file
names are cut for that reason. Text was not given the same care. Arabic (2 bytes
per letter) lands exactly on the limit at 4,096 letters, so it passes by luck.

A second door into the same room: `normalizer.rb:81` uses
`callback.fetch('message')`. Telegram marks that field as optional. If it is ever
missing, the error is a `KeyError`, which is not a channel error at all. It
escapes the gateway and stops every channel (see finding 3 for that path), and
after a restart it happens again. I could not show a way for a user to cause
this for a bot that only sends its own buttons, so I rate that door "cannot
happen today" and do not ask for code for it alone. The fix below closes it for
free.

The admission step already has a polite answer for over-long text:
`refuse_admission(envelope, :inbound_too_large, ...)` in `gateway_admission.rb:93`.
It can never be reached for these messages, because they die earlier.

**Recommended fix (simplest).** Two small changes.

1. Raise `InboundEnvelope::MAX_TEXT_BYTES` to 16,384 (the same number
   `Delivery::MAX_TEXT_BYTES` already uses). Every text Telegram can send then
   fits, and the existing "too large" reply does its job where a deployment
   wants a lower limit.
2. In `Transport#poll`, convert updates one at a time. If one cannot be
   converted, turn it into the existing "unsupported" envelope for that update
   number (the normalizer already has `unsupported_envelope`). It is then
   recorded as ignored and the read position moves on. This is the same rule
   the gateway already applies one step later in `Gateway::Admission#admit`
   ("it never stops the gateway, which would otherwise read the same message
   again after every restart").

**How to prove the fix.** A gateway test: the transport returns two updates, the
first with `'中' * 3000`, the second a normal text from a bound user. Assert
`serve_once` returns `:served`, the read position moved past both, and the
second message was queued. Today `serve_once` returns `:transient` and the
position does not move.

---

### 3. A normal network blip stops every channel and exits the process

**What is wrong.** The Telegram client turns only five kinds of failure into its
own "temporary" error: connect timeout, read timeout, connection reset, timed
out, and bad JSON. The most common real failures are not on the list: no DNS
answer (laptop offline or asleep), connection refused, no route to host, TLS
handshake error, and the server closing the connection early. These come out
raw. The gateway loop does not catch them. The thread supervisor catches them
and stops **all** channels, and the process exits with status 1.

**Evidence.**

`gems/tamoz-telegram/lib/tamoz/telegram/client.rb:58`

```ruby
rescue Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNRESET, Errno::ETIMEDOUT, JSON::ParserError => e
```

`gems/tamoz-agent-cli/lib/tamoz/agent/cli_comms_loops.rb:54-55` and `:69-73`

```ruby
rescue StandardError => e
  supervised_failure(e, failures, surfaces)
...
def supervised_failure(error, failures, surfaces)
  failures << error
  stop_loops(surfaces)
  :storage_failed
```

`gems/tamoz-agent-cli/lib/tamoz/agent/cli_child_processes.rb:56-60`: `tamoz start` runs the gateway and the worker as child processes. When one exits, it stops the others and does not start anything again:

```ruby
sleep 0.5 until stopping || (exited = exited_child(children))
report_exit(exited, logs) if exited
...
stop_children(children)
stopping ? 0 : 1
```

Reproduction (the HTTP object is a stand-in that raises; nothing touches the network):

```
SocketError on a poll -> SocketError (a Comms error the gateway backs off on? false)
Errno::ECONNREFUSED on a poll -> Errno::ECONNREFUSED (... false)
Errno::EHOSTUNREACH on a poll -> Errno::EHOSTUNREACH (... false)
Errno::ENETUNREACH on a poll -> Errno::ENETUNREACH (... false)
OpenSSL::SSL::SSLError on a poll -> OpenSSL::SSL::SSLError (... false)
EOFError on a poll -> EOFError (... false)
Errno::EPIPE on a poll -> Errno::EPIPE (... false)
```

**Why it matters.** The Mac sleeps, or the Wi-Fi drops for ten seconds. The next
long poll fails with a DNS error. The gateway process prints "comms delivery stopped
on SocketError" and exits. `tamoz start` sees a child exit, stops the worker
too, and exits with status 1. The bot and any running work stay down until a
person restarts them. The
gateway already has a careful back-off for temporary failures
(`gateway.rb:179-184`, 1 second doubling to 30). It is simply never reached for
the failures that happen most.

It is worse on the sending side. The drainer marks a reply as "send started"
(`delivery_drainer.rb:95`) before the call. If the call then fails with
"connection refused", the error kills the drainer thread. On the next start the
cleanup (`comms_outbox.rb:113-119`) finds a started send with an expired claim
and marks it `unknown`. An `unknown` reply is never sent again. So the reply is
lost, although the connection was never even opened.

**Deep dive.** The download path is already right: `client.rb:81-82` catches
`StandardError` and calls it temporary. The gateway's attachment code is tested
against `SocketError` (`test/comms_gateway_test.rb:222`). Only the main `call`
path has the short list. The stream feed has its own list
(`sse_transport.rb:15-18`) that does include `SocketError` and
`ECONNREFUSED`, so the two HTTP clients in this area disagree about what a
network failure is.

**Recommended fix (simplest).** In `Client#call`, widen the rescue to
`SocketError, SystemCallError, OpenSSL::SSL::SSLError, EOFError, IOError,
Timeout::Error, JSON::ParserError` (every `Errno::` error is a
`SystemCallError`). The existing mapping below it stays as it is: a read becomes
"temporary", a send becomes "maybe sent". One line.

A possible follow-up, only if the owner wants it: a send that failed before the
connection opened (DNS, refused, connect timeout) was certainly not sent, so it
could be released for a retry instead of being marked unknown. That is a second
rule, so I would write it into a future plan, not build it now.

**How to prove the fix.** A client test that loops over the seven errors above,
raises each from a stand-in HTTP object, and asserts
`Comms::TransientTransportError` for a read and `Comms::AmbiguousDeliveryError`
for a send. Today all seven fail. A gateway test: the transport's `poll` raises
`Comms::TransientTransportError`; assert `:transient` (this one passes today and
shows the back-off is already in place).

---

### 4. A reply that Telegram clearly refused is recorded as "maybe sent" and is lost without a word

**What is wrong.** When Telegram answers a send with a clear "no" (HTTP 400
"can't parse entities", HTTP 400 "message is too long", HTTP 403 "bot was
blocked by the user", HTTP 400 "chat not found"), the client raises the error
that means "the send may or may not have happened". The drainer stores the reply
as `unknown`. Nothing retries it and nothing tells anyone. An `unknown` row
waits for the operator to settle it by hand (`resolve_delivery`,
`gems/tamoz-sqlite/lib/tamoz/sqlite/comms_outbox.rb:171-181`). The user gets
nothing.

**Evidence.**

`gems/tamoz-telegram/lib/tamoz/telegram/client.rb:127`, `:132-136`, `:192-197`

```ruby
else raise refused(idempotent, body, response.code)
...
def refused(idempotent, body, code)
  description = idempotent ? described(body) : ''
  ...
  transport_failure(idempotent, "telegram api error #{code}")
...
Comms::AmbiguousDeliveryError.new("send may or may not have happened (#{message})")
```

`gems/tamoz-comms-gateway/lib/tamoz/comms/delivery_drainer.rb:155-158`

```ruby
rescue Comms::AmbiguousDeliveryError
  ...
  { status: 'unknown', receipt: nil }
```

Reproduction (stand-in HTTP object returning Telegram's real error bodies):

```
HTTP 400 cannot parse entities on a send -> Tamoz::Comms::AmbiguousDeliveryError: send may or may not have happened (telegram api error 400)
HTTP 403 bot was blocked by the user on a send -> Tamoz::Comms::AmbiguousDeliveryError: send may or may not have happened (telegram api error 403)
```

**Why it matters.** A user asks a question, then deletes their message or
clears the chat while the agent is still working. The answer is sent as a
reply to that message (`transport.rb:66`, `reply_to_message_id`, with no
"send anyway" flag). Telegram answers 400 "message to be replied not found"
(this is Telegram's documented behaviour; I did not test it against Telegram,
because no network call was allowed).
The record says "unknown". The user sees the "typing" sign stop and then
nothing, after ten minutes of paid model work. The same happens when a user
has blocked the bot (403): every later reply to that chat becomes one more
"unknown" row for the operator to settle by hand. The honest record in both
cases is "failed: Telegram refused it". Also, the description Telegram sent
(the only clue to the cause) is thrown away for sends:
`description = idempotent ? described(body) : ''`.

A rarer trigger of the same path: replies are cut into parts by counting Ruby
characters (`gems/tamoz-comms/lib/tamoz/comms/rendering.rb:42`,
`ceiling = [part_characters, 4096].min`), while Telegram counts an emoji as
two. The default part size is 3,500, so a part needs about 600 emoji to go
over. I mention it only because that `4096` is a Telegram number sitting in
the generic channel gem.

**Deep dive.** The "maybe sent" state exists for a good reason: a timeout after
the request left really is uncertain, and a blind retry could send twice. A
complete answer from Telegram with `ok: false` and a 4xx status is the opposite
case: the outcome is known. The drainer already knows how to record a known
failure: `mark(row, 'failed', { 'reason_code' => 'authentication_refused' }, now)`
at `delivery_drainer.rb:124`. Only the client's mapping is missing. A 5xx answer
should stay "maybe sent".

`api_result` (`client.rb:157`) has the same mapping for an HTTP 200 that carries
`ok: false`.

**Recommended fix (simplest).** In the client, when a send gets a 4xx answer
(other than 401, 409 and 429, which already have their own meaning), raise a
definite-refusal error that carries the status and Telegram's description.
There is no such class in `gems/tamoz-comms/lib/tamoz/comms/errors.rb` today, so
this adds one small class to the comms facade. In
`DeliveryDrainer#send_delivery`, map it to
`{ status: 'failed', receipt: { 'reason_code' => 'refused', ... } }`. For the deleted-question case, also send
`'allow_sending_without_reply' => true` next to `reply_to_message_id` in
`Transport#send_params`: one parameter, and the answer arrives even when the
question is gone. Sending a plain-text fallback is a second mechanism: put it in
a future plan.

**How to prove the fix.** A client test: a stand-in 400 answer on `sendMessage`
raises the new error, not `AmbiguousDeliveryError`. A drainer test: a transport
whose `deliver` raises the new error leaves the outbox row `failed` with a
reason, not `unknown`.

---

### 5. A received file can stay on disk for 24 hours, or forever, on several paths

**What is wrong.** The owner's rule is that a received channel file is never
stored: it is a temporary handoff, deleted once the turn has read it (the
"received file is never stored" decision, ADR-064). The file is deleted in
exactly two places. Every other path relies on a sweep that removes files older
than 24 hours, and the sweep only runs inside a successful gateway pass.

**Evidence.**

The two deletes:

`gems/tamoz-comms-gateway/lib/tamoz/comms/gateway_attachments.rb:30-31`

```ruby
outcome = admit_request(labelled, now:, attachment: stored)
@attachments.delete(stored.fetch('handoff')) unless outcome == :enqueued
```

`gems/tamoz-agent-session/lib/tamoz/agent/session_work.rb:48`

```ruby
@attachment.discard(state[:attachment]) if state[:attachment] && state.fetch(:work_step_count).zero?
```

The sweep: `gateway_attachments.rb:12` and `:34`, called from `gateway.rb:144`

```ruby
HANDOFF_TTL_S = 86_400
def sweep_handoffs = @attachments&.sweep(older_than: HANDOFF_TTL_S)
```

Paths where the file outlives the turn:

1. `gateway_attachments.rb:30`: if `admit_request` raises (for example a
   database error), line 31 never runs. The file stays.
2. `session_work.rb:25` and `:28`: the turn opens straight into its end
   (`return base if base[:next_node] == 'terminal'`) or into "research is not
   available". `opened` is never called, the first step never runs, the file is
   never deleted. `discard` has exactly one caller in the repo (line 48).
   (Partly suspected: I did not trace which earlier step can set `terminal`
   for a turn that carries a file.)
3. A queued request that the user cancels before a worker picks it up. No step
   runs. (Suspected: I did not read the cancel path. A test that queues a file,
   cancels, and lists the spool folder would confirm it.)
4. `work_attachment.rb:55`: `@configuration.attachment_spool&.delete(...)`. A
   worker built without a spool silently skips the delete.
5. The worker crashes between reading the file and its first step. The retry
   deletes it, so this one is fine unless the request is never retried.
6. No gateway is running (the channel was removed, or the bot is stuck as in
   finding 2: the sweep at `gateway.rb:144` is after the admit loop and is
   skipped on every failed pass). Then nothing sweeps at all.

**Why it matters.** A user sends a private PDF, then cancels. The PDF sits in
the runtime folder for up to a day, or with no end if the gateway is off. That
is "stored" in the plain sense of the word, which the rule says must not happen.
The files are private to the user account (mode 0600), which limits the harm.

**Deep dive.** The spool itself is small and right: atomic write, private mode,
name checked, digest checked on read (`attachment_spool.rb`). The weakness is
only in who calls `delete`. The sweep is a safety net, and 24 hours is a long
net for a rule that says "deleted once the turn has read it".

**Recommended fix (simplest).**

- Gateway: wrap lines 30-31 in `begin ... ensure` so the file is deleted unless
  the outcome was `:enqueued` (an exception counts as "not enqueued").
- Worker: delete the file where the turn ends too, not only at the first step.
  The seam is the same `WorkAttachment#discard`, called from the terminal path
  in `session_work.rb`. `delete` already ignores a missing file, so calling it
  twice is safe.
- Shorten `HANDOFF_TTL_S` to something near the longest time a request may wait
  in the queue (an hour, say). Owner's call.

**How to prove the fix.** Gateway test: make `admit_and_enqueue` raise, then
assert the spool folder is empty (today: one file). Session test: a turn with an
attachment that goes straight to terminal; assert the spool folder is empty
afterwards (today: one file).

---

### 6. The stream worker's development port listens on every network interface with no login and no encryption

**What is wrong.** With `--port`, the worker binds `0.0.0.0`, which means every
network the machine is on, not only the machine itself. The connection has no
encryption and no check of who is calling. The class comment says production
uses "the socket + mTLS", but the Ruby side always asks for an insecure port,
for the socket too.

**Evidence.** `gems/tamoz-stream/lib/tamoz/stream/worker_server.rb:80` and `:84`

```ruby
@server.add_http2_port(address, :this_port_is_insecure)
...
@socket ? "unix://#{@socket}" : "0.0.0.0:#{@port || 0}"
```

`bin/tamoz-stream-worker:44-45`

```ruby
[:socket, "--socket PATH", "UDS socket to bind (production; mTLS at the socket)"],
[:port, "--port N", Integer, "TCP port to bind (development)"],
```

**Why it matters.** A developer runs the worker with `--port` on a laptop in a
café or on an office network. Anyone on that network can call the worker, start
episodes, and spend the developer's model budget. With `--runtime-dir` the
worker also exposes the operator's read-only probes to those episodes.

**Deep dive.** For the socket form, protection rests on the file permissions of
the socket's folder. I did not find code here that sets them; that is the job
of whoever creates `/run/tamoz`. The words "mTLS at the socket" describe
something the Go side or the deployment may do; nothing in this repo does it.
(Suspected for the socket; confirmed for the port.)

**Recommended fix (simplest).** Change the development address to
`127.0.0.1:#{@port || 0}`. One word. If a developer really needs another
machine to reach it, that is a new option for a future plan. Also correct the
comment so it does not promise mTLS that this code does not set up.

**How to prove the fix.** A unit test that builds a `WorkerServer` with
`port: 0` and asserts the address it binds starts with `127.0.0.1:` (the
`address` method is private; test through a small reader or `send`).

---

### 7. The stream notification feed never resets its reconnect wait; a stop signal can be ignored for 30 seconds after a re-sync

**What is wrong.** Each reconnect doubles the wait, up to 10 seconds. A good
connection never sets it back to the start. After six disconnects in the life
of the process, every later reconnect waits the full 10 seconds, even after
hours of healthy streaming. A clean close by the server also doubles the wait.

**Evidence.** `gems/tamoz-stream/lib/tamoz/stream/sse_transport.rb:48`, `:58-63`, `:109-112`

```ruby
state = { cursor:, delay: @reconnect_delay }
...
connect(yielder, state, credential)
return false unless @reconnect_on_eof
reconnect(state)
...
def reconnect(state)
  sleep_before_retry(state[:delay])
  state[:delay] = next_delay(state[:delay])
end
```

Nothing ever assigns `state[:delay] = @reconnect_delay` again.

The list of errors that cause a reconnect (`:15-18`) has no TLS error
(`OpenSSL::SSL::SSLError`), no "no route to host", and no broken pipe. Those
leave the transport as a raw error.

A third detail in the same file: `resnapshot` (`:72-85`) opens a second
connection through `stream_once`, whose `ensure` (`:124-126`) then sets `@http`
to nothing. The feed reader calls `resnapshot` from inside the first
connection's read loop (`outcome_subscriber.rb:108`). After that, `stop`
(`:87-93`) no longer holds the live connection, so a stop signal cannot cut the
read short. Shutdown then waits for the read timeout, up to 30 seconds.

**Why it matters.** The feed tells Tamoz the outcome of actions. With a
30-second read timeout (`:32`) a quiet feed reconnects often, so the wait
reaches 10 seconds quickly and stays there. Each reconnect then adds up to 10
seconds of blindness. For the missing errors: the launcher
(`bin/tamoz-stream-subscriber:87-94`) catches every error, logs it, waits one
second and starts a new pass. So a TLS hiccup does not end the feed. It only
skips the transport's own growing wait and logs an error where a warning would
do. That half is therefore a tidiness point, not a failure.

**Recommended fix (simplest).** Set `state[:delay] = @reconnect_delay` when the
first frame of a connection arrives (inside the block in `connect`). In
`stream_once`, restore the earlier `@http` in the `ensure` instead of clearing
it (keep the previous value in a local variable). Adding
`OpenSSL::SSL::SSLError`, `Errno::EHOSTUNREACH`, `Errno::ENETUNREACH` and
`Errno::EPIPE` to `RETRYABLE_ERRORS` is optional tidying.

**How to prove the fix.** With the existing `http_factory` stand-in: fail
three times, then deliver one frame, then fail once more. Record the waits.
Assert the last wait equals `reconnect_delay`. Today it is eight times that.

---

### 8. One stalled send or "typing" signal can hold up every reply for 65 seconds

**What is wrong.** Every Telegram call uses the read timeout made for the long
poll: 65 seconds. That includes `sendMessage`, `editMessageText`, the "typing"
signal and button answers. The drainer's claim on a message lasts 30 seconds.

**Evidence.** `gems/tamoz-telegram/lib/tamoz/telegram/client.rb:21` and `:55`

```ruby
DEFAULT_READ_TIMEOUT = 65.0
def call(method, params, idempotent: false, read_timeout: @timeouts.read_timeout)
```

`gems/tamoz-comms-gateway/lib/tamoz/comms/delivery_drainer.rb:12`

```ruby
CLAIM_TTL_S = 30.0
```

Only `getFile` passes a shorter timeout (`transport.rb:73-74`).

**Why it matters.** One stalled "typing" call can hold the single drainer
thread for 65 seconds, and every reply to every chat waits behind it. A send
that takes 40 seconds also outlives its own 30-second claim. I checked whether
that causes a wrong record. It does not today: `mark_delivery`
(`gems/tamoz-sqlite/lib/tamoz/sqlite/comms_outbox.rb:157-168`) checks the owner
and not the expiry, and only the same drainer thread runs the expired-claim
cleanup, at the start of its next pass. So the cost is the stall, not a double
send. The two numbers are still the wrong way round, and a second drainer would
turn that into a real problem.

**Recommended fix (simplest).** Give `Client#call` a short default read timeout
(say 15 seconds) and let only `getUpdates` pass the long one, the same way
`getFile` already passes its own. Keep the send timeout below `CLAIM_TTL_S`.

**How to prove the fix.** A client test with a stand-in HTTP object that
records `read_timeout=`: assert `sendMessage` and `sendChatAction` set a value
below 30, and `getUpdates` sets the poll timeout plus a margin.

---

### 9. The gateway says nothing when a pass fails; a stuck bot leaves no trace

**What is wrong.** When a pass fails, the gateway returns `:transient` and
sleeps. It writes no log line and keeps no count that an operator can see. The
error object is dropped.

**Evidence.** `gems/tamoz-comms-gateway/lib/tamoz/comms/gateway.rb:157-158` and `:165-166`

```ruby
rescue Comms::TransientTransportError, Comms::CommsError
  :transient
...
rescue Comms::TransientTransportError
  nil
```

**Why it matters.** Finding 2 would have been found in minutes if the gateway
had printed "pass failed: ValidationError: text must be a bounded string" once.
Instead the bot is silent, the process is alive, and the only clue is that no
message arrives. The catch-all also hides real bugs: any `CommsError` raised
while admitting one message (not only network errors) is treated as "try the
whole batch again".

**Recommended fix (simplest).** In the `rescue` at `gateway.rb:157`, `warn` the
error class and message when the failure is new or differs from the last one
(one instance variable; no new mechanism). The rest of the gateway already uses
`warn` for this kind of note (`gateway_admission.rb:16`,
`gateway_attachments.rb:49`). Messages built by the client contain only the
method name and the error class, never the token, so this is safe to print.

**How to prove the fix.** `capture_io` around `serve_once` with a transport
whose `poll` raises `Comms::ValidationError`: assert the error class appears on
standard error. Today the output is empty.

---

### 10. When the stream says "you are too slow", the feed reader reconnects at once, with no wait

**What is wrong.** The stream service can send a control message that means
"you read too slowly, I am cutting you off". The feed reader ends its pass, as
designed. The launcher's loop then starts the next pass immediately. The only
`sleep` in that loop is on the error path. So the answer to "slow down" is an
instant new connection.

**Evidence.** `gems/tamoz-stream/lib/tamoz/stream/outcome_subscriber.rb:112-116`

```ruby
when "subscriber_too_slow"
  # Backpressure: the pass ends here; the next pass resumes from the
  # last acknowledged cursor. ...
  false
```

`bin/tamoz-stream-subscriber:87-94`

```ruby
until stopping
  begin
    subscriber.run(transport:)
  rescue StandardError => error
    logger.error("subscriber error=#{error.class}: #{error.message}")
    sleep(1) unless stopping
  end
end
```

**Why it matters.** If Tamoz's handlers are slow for a while (a busy database,
say), the service cuts the reader off, the reader is back within milliseconds,
is cut off again, and so on. Each round opens a new HTTP connection and writes
log lines. It makes a slow moment worse for both sides. The same instant restart
happens after a pass that ended on a bad event; that one is bounded by the
retry count (`outcome_subscriber.rb:241-251`), so it ends by itself.

**Deep dive.** A new pass also calls `transport.open`, which builds a fresh
state with the shortest wait (`sse_transport.rb:48`). So the transport's own
growing wait (finding 7) does not protect here either. What the Go service does
on a fast reconnect is not visible from this repo.

**Recommended fix (simplest).** In the launcher loop, sleep one second after
every pass that returns while not stopping (move the existing `sleep(1)` below
the `begin ... end`). One line moved.

**How to prove the fix.** The loop lives in a script, so the cheap proof is a
test of a small extracted method, or a script-level test with a stand-in
transport that always yields one `subscriber_too_slow` frame and counts how
many passes start in 200 milliseconds. Today the count is in the hundreds; after
the fix it is one.

---

## What is good here (short)

- **Inbound messages are not lost or doubled in the normal path.** Each update
  is recorded in the database first; the read position is saved after the whole
  batch (`gateway.rb:143-145`); a re-read update is recognised
  (`inbound_observed?`, `admit_and_enqueue` returning `:duplicate`). A crash
  between the two steps gives a re-read, not a loss.
- **Sends are never blindly retried.** A timeout on a send is recorded as
  "unknown" instead of sending twice. `Net::HTTP` is used with POST, so Ruby's
  built-in silent retry does not apply. I checked that Ruby's `net/http` does
  not restart a streaming GET in the middle of the body either
  (`count = max_retries # Don't restart in the middle of a download`), so the
  stream feed cannot replay from an old cursor by accident.
- **Telegram's "slow down" answer is obeyed.** HTTP 429 carries `retry_after`,
  the poller sleeps at least that long (`gateway.rb:184-186`), the drainer puts
  the message back and waits (`delivery_drainer.rb:99-101`, `:132-136`).
- **Who may talk fails closed.** An empty allow-list admits nobody
  (`admission.rb:89-97`), group chats are refused, an inactive binding is
  rejected. Button presses skip the allow-list step but are tied to the exact
  person, chat and message the prompt was sent to
  (`gateway_callbacks.rb:75-81`), and a prompt can be used once.
- **The bot token stays out of messages.** Errors carry only the method name
  and the error class (`client.rb:63-65`). The token is in the URL path, as
  Telegram requires, but that path is never put into an error text. The API
  address is limited to Telegram or the local machine (`client.rb:41-43`), so a
  wrong setting cannot send the token elsewhere. File paths from Telegram are
  checked before they are put into a URL (`client.rb:25`, `:70`).
- **The voice server is careful.** Every read has a deadline and a size limit,
  the token is compared in constant time against a stored digest, unknown
  hosts are refused, at most 16 connections are served
  (`talk/server.rb`, `talk/http.rb`).
- **The channel seam is clean.** The generic channel gems contain no Telegram
  code. The word appears only in comments
  (`delivery_drainer.rb:13`, `transport.rb:12`, `authority_evidence.rb:12`).
  The one leak I saw is the number 4096 noted in finding 4.
- **Shutdown is thought through.** Signals are handed to a thread because the
  lease release writes to the database (`cli_comms_loops.rb:19-23`); the poller
  lease is released in `ensure` (`gateway.rb:108-110`).

## Not checked (be honest)

The time limit was 25 minutes. I did not read these, so I make no claim about them:

- `gems/tamoz-stream`: `situation_request.rb` (1,058 lines), `evidence_client.rb`,
  `approval_relay.rb`, most of `outcome_subscriber.rb`, `decision_builder.rb`,
  `episode_worker.rb`, `draft_runner.rb`, `capability_host.rb`,
  `verification_store.rb`, `artifact_store.rb`. That is most of the stream gem.
  Lease loss, heartbeats and back-pressure on the stream side are **not
  audited**. Whether the generated protocol files match the Go repository was
  not checked (the Go code is not in this repo).
- `gems/tamoz-comms`: `outbox_delivery_sink.rb`, `outbox_approvals.rb`,
  `approval_prompt.rb`, `delivery.rb`, `rendering.rb` (how long replies are
  split), `pairing_challenge.rb`, `decision_record.rb`, `surface_rules.rb`.
- `gems/tamoz-comms-gateway`: pairing, commands, cancel commands, answers,
  clarifications, status, replies, context controls.
- `gems/tamoz-telegram/lib/tamoz/telegram/setup.rb` (where the token is first
  typed in and saved).
- `gems/tamoz-talk`: `hub.rb`, `inbox.rb`, `api.rb`, `speaker.rb`,
  `event_log.rb`, `setup.rb`, `wav.rb`. In particular I did not check whether
  recorded voice from the talk page follows the "never stored" rule.
- `gems/tamoz-scheduler`: `grant_intersector.rb`, `schedule_validator.rb`,
  `occurrence.rb`, and the one-time ("at") kind beyond its two small methods.
  Double firing after a restart was not tested; the run identity is built from
  schedule, revision and time, which should prevent it, but I did not prove it.
- The SQL behind the channel store (`gems/tamoz-sqlite`, outside my area) was
  read only where a finding needed it.
- `docs/TELEGRAM_COMMUNICATION_FLOW_CONTRACT_2026-08-12.md`,
  `docs/channels-abstraction-2026-10-10/`, the `top100` audit and
  `docs/STREAM_WORKER_IMPLEMENTATION_AUDIT_2026-08-12.md` were **not read**,
  only searched for the key words of findings 2, 3 and 4 (no match). So apart
  from finding 1, I cannot rule out that a finding here repeats an older one.
- No test file from the repo was run as is. No `rake` task was run.
