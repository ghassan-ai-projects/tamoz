# The model path — deep audit, 2026-12-19

This report covers the code that actually talks to the model: how a request is sent, how a provider
error is sorted, what is retried, and what happens to a bad or cut-off answer.

Time box: about ten minutes of reading and one reproduction script. Depth was put on error sorting,
retries and bad answers. The list at the end says what was not read.

## What I read

- `gems/tamoz-agent-kernel/lib/tamoz/agent/episode_model_transport.rb` (all 354 lines) and its parts
  `episode_model_transport/wire.rb` and `response.rb`. This is the one class that sends HTTP to a provider.
- `gems/tamoz-agent-kernel/lib/tamoz/agent/episode_model_call.rb` (the journaled call on the episode path).
- `gems/tamoz-agent-kernel/lib/tamoz/agent/model_windows.rb`, `data/model_windows.yml`, and the window and
  timeout lines of `model_client_factory.rb`.
- `gems/tamoz-agent-kernel/lib/tamoz/agent/effect_dispatcher.rb` lines 150–235 (how a raised error becomes a
  recorded outcome) and `errors.rb` (the model error class).
- `gems/tamoz-agent-session/lib/tamoz/agent/session_effects.rb` (`model_call`, `generated`, `converse`,
  `until_cancelled`) and `session_work.rb` (`stepped`, `called`, `answered`, `cut_off`, `finish`, `failed_step`).
- `gems/tamoz-harness/lib/tamoz/harness/tool_calls.rb` (how tool-call arguments are parsed).
- `gems/tamoz-context-engine/lib/tamoz/context_engine/token_meter.rb` (the token estimate).

Reproduction: a throwaway script made a subclass of the real transport whose only change was that the
private `post_request` returned a prepared `Net::HTTP` response. Everything else (retry loop, error
sorting, answer parsing) was the real code. No network request was made. The script is deleted.

## Summary table

| # | Title | Severity | Confidence | Effort |
|---|---|---|---|---|
| 1 | The work loop sends each model request exactly once: one "slow down" or "briefly unavailable" answer ends the whole turn | High | Confirmed by reproduction (transport) and by reading (turn result) | S |
| 2 | A timeout, a dropped connection, and even a refused connection all become "outcome unknown" and block the turn, although the same code says a model call is safe to send again | High | Confirmed by reproduction (error class) and by reading (turn result) | S |
| 3 | Only two HTTP statuses count as "try again"; server error 500, 502, 504, overloaded 529 and timeout 408 fail at once. A long "retry after" is cut to 30 seconds | Medium | Confirmed by reproduction | S |
| 4 | An empty model answer finishes the turn as if it were the answer | Medium | Confirmed by reproduction (transport) and by reading (turn result) | S |
| 5 | A tool call cut off at the output limit is not treated as cut off; the model is told its JSON is invalid | Medium | Confirmed by reproduction (transport) and by reading | S |
| 6 | "Prompt too long" is recognised only on HTTP 400; the same message on 413 is a plain failure, so the recovery step does not run | Low | Confirmed by reproduction | S |
| 7 | Cost is always recorded as zero, and cached and reasoning tokens are dropped on the episode path | Low | Confirmed by reading | S |
| 8 | Token estimate is "bytes divided by 4"; not measured for non-Latin text | Low | Suspected | S |
| 9 | Small leftovers: an unreachable `rescue`, and a file that cannot be loaded alone | Low | Confirmed by reading / reproduction | S |

## Findings

### 1. The work loop sends each model request exactly once

**What is wrong.** The transport can retry a rate-limited request, but only when the caller passes
`max_retries`. The default is zero. Only the episode path passes a number. The work loop (the
tool-calling conversation, which is the path people use most) and the session's plain `generate` never
pass it. So one "429 slow down" or "503 briefly unavailable" answer fails the step, and a failed step
ends the turn.

**Evidence.**

- `gems/tamoz-agent-kernel/lib/tamoz/agent/episode_model_transport.rb:200` — the default:
  `def exchange(request_bytes, logical_call_id: nil, frame_digest: nil, max_retries: 0)`
- Same file `:116` — the conversation call passes nothing:
  `envelope_bytes, = exchange(request_bytes, logical_call_id: "model.converse.#{stage}")`
- Same file `:89-92` — `generate` calls `call(request_bytes, logical_call_id: ...)`, again with no `max_retries`.
- The only caller that passes a number: `gems/tamoz-agent-kernel/lib/tamoz/agent/episode_nodes.rb:357`
  `provider_retries: budget.provider_retries_left(state.fetch(:budget_state, nil)),`
- What the work loop does with the failure: `gems/tamoz-agent-session/lib/tamoz/agent/session_work.rb:305-310`
  `failed_turn("the model call failed: ...")` → `stopped("The work turn stopped: #{reason}.", reason, 'work_failed')`

Reproduction output (first answer 429, second answer would have been a good 200):

```
call max_retries=2, first answer 429:       requests_sent=2 pauses=[2]
converse (work loop), first answer 429:     requests_sent=1 pauses=[] => ModelCallError: model_call/http_failure status=429
generate (session), first answer 429:       requests_sent=1 pauses=[] => ModelCallError: model_call/http_failure status=429
```

**Why it matters.** A user is forty tool calls into a long task on the Z.ai coding plan. The provider
answers one request with "slow down". The turn stops with "The work turn stopped: the model call
failed". The good second answer was two seconds away. The memory note for this project already says
Z.ai "adjusts with load", so this is not a rare case.

**Recommended fix.** Give the conversation and `generate` calls the same small fixed retry count the
transport already knows how to use (the pause list has two entries, so 2). One constant, passed in
`converse` and `generate`. No new mechanism. The effect identity does not change: the retry happens
inside one journal attempt and re-sends the same frozen request bytes, so the rule "identity comes from
the request, never the answer" (the effect journal rule, ADR-016) still holds.

**How to prove the fix.** A test with a scripted HTTP server (or the same `post_request` stand-in) that
answers 429 then 200 to `converse`. Today it raises `model_call/http_failure status=429`. After the fix
it returns the conversation and the pause recorder holds `[2]`.

### 2. A timeout or dropped connection blocks the turn as "outcome unknown"

**What is wrong.** Every network-level error is turned into "the outcome is unknown". For a tool that
changes the world that is right. For a model call it is not: a model call changes nothing outside, and
the session code says so in its own comment and marks the call as safe to repeat. But the "unknown"
result is never retried in the running turn. It ends the turn as blocked. This also covers the cases
where nothing was sent at all (connection refused, name lookup failed, connect timeout).

**Evidence.**

- `gems/tamoz-agent-kernel/lib/tamoz/agent/episode_model_transport.rb:287-288`
  `rescue Timeout::Error, IOError, SystemCallError, SocketError, Net::ProtocolError`
  `raise EffectUnknownError, "model call outcome is unknown"`
- `gems/tamoz-agent-session/lib/tamoz/agent/session_effects.rb:97-98,105` — the claim:
  `# One tool-calling conversation turn. A model call changes nothing outside,`
  `# so an unanswered one is safely retried (:idempotent).` and `safety: :idempotent`
- `gems/tamoz-agent-kernel/lib/tamoz/agent/effect_dispatcher.rb:192-203` — the dispatcher records it as
  final and does not retry: `status: :unknown` with the comment `never repair it`.
- `gems/tamoz-agent-session/lib/tamoz/agent/session_work.rb:136-138` — the turn ends:
  `@services.evidence.blocked_update(call, 'work model call outcome is unknown', ...)`
  and `session_evidence.rb:171-172` sets `next_node: 'terminal'`, `terminal_reason: 'effect_unknown'`.
- Dead code that shows the intent was different: `episode_model_transport.rb:206`
  `rescue URI::InvalidURIError, SocketError, SystemCallError => e` → `transport_failure`. `SocketError` and
  `SystemCallError` can never arrive here, because line 287 has already turned them into `EffectUnknownError`.

Reproduction output (the socket layer was replaced by a stand-in that raises "connection refused"; nothing was sent):

```
connection refused (nothing sent): Tamoz::EffectUnknownError: model call outcome is unknown
```

**Why it matters.** A reasoning model thinks past the read timeout once, or the Wi-Fi drops for a
second. The turn ends as "blocked: work model call outcome is unknown". The user has to start the turn
again by hand. With finding 1, this means the work loop has no tolerance at all for a provider or
network blip.

**Recommended fix.** Simplest: in the transport's retry loop, treat a network error on a model request
the same as a retryable status, within the same small retry count from finding 1. Raise
`EffectUnknownError` only when the retries are used up. Then delete the unreachable `rescue` on line 206.
Do not add a second retry layer in the session. The episode path uses the same loop, and there the
retries stay bounded by the episode budget as today.

**How to prove the fix.** A test where the first send raises `Errno::ECONNRESET` and the second returns
200. Today `converse` raises `EffectUnknownError`. After the fix it returns the answer.

### 3. Only 429 and 503 count as "try again"; a long "retry after" is cut short

**What is wrong.** The list of retryable statuses has two entries. A gateway that answers 500, 502 or
504, or a provider that answers 529 "overloaded", fails the call at once, even when retries are
budgeted. Separately, when the provider says "retry after 120 seconds", the code waits 30 and tries
again, which is sooner than asked and likely to burn the retry.

**Evidence.**

- `episode_model_transport.rb:39-41`
  `RETRYABLE_STATUSES = %w[429 503].freeze`, `RETRY_PAUSES = [2, 6].freeze`, `MAX_RETRY_PAUSE = 30`
- `:225-226` `return [advised, MAX_RETRY_PAUSE].min if advised&.positive?`

Reproduction output (retries allowed: 2; a good answer was ready as the second response):

```
first answer 500: requests_sent=1 pauses=[] => model_call/http_failure status=500
first answer 502: requests_sent=1 pauses=[] => model_call/http_failure status=502
first answer 504: requests_sent=1 pauses=[] => model_call/http_failure status=504
first answer 529: requests_sent=1 pauses=[] => model_call/http_failure status=529
first answer 408: requests_sent=1 pauses=[] => model_call/http_failure status=408
429 with Retry-After 120: requests_sent=2 pauses=[30]
```

**Why it matters.** OpenRouter and the OpenCode gateway sit in front of other providers. A bad upstream
shows as 502 or 504. An episode with a retry budget still fails on the first one.

**Recommended fix.** Add `500 502 504 529` to the list. That is one line. For the long "retry after":
when the advised wait is longer than the cap, do not retry; fail with the 429 so the caller sees the
real reason. That is less machinery than waiting two minutes inside a step.

**How to prove the fix.** The reproduction above as a table test: each status followed by 200 must end
with `requests_sent == 2`. Today each ends with 1.

### 4. An empty model answer finishes the turn as if it were the answer

**What is wrong.** On the conversation path a missing answer text is turned into an empty string. An
empty string with no tool calls is then treated as the model's final answer. The other path (plain
`generate`) refuses a missing text as an invalid response, so the two paths disagree.

**Evidence.**

- `episode_model_transport.rb:244` `content: String(message["content"] || ""), ...`
- `session_work.rb:189-195` — only the cut-off case is caught; otherwise, with no tool calls:
  `return finish(state, projection.fetch('content'), update) if refusal.nil?`
- `session_work.rb:274` `answer: content` with `satisfied:` true when the status is `done` or `verified_no_changes`.
- The strict path for comparison: `episode_model_transport/wire.rb:40-41`
  `raise ProtocolError, 'episode model response has no assistant content'`
- The route table itself warns this can happen: `data/model_windows.yml`, the `opencode_go/deepseek-v4.1-flash`
  note: `It reasons before it answers (the text comes back in reasoning_content)`.

Reproduction output (answer body: `"content": null, "reasoning_content": "thinking"`, finish reason `stop`):

```
converse: content null, no tool calls => content="" tool_calls=[] finish=stop
```

The transport part is reproduced. The turn result is from reading `answered` and `finish`; I did not run
a full session.

**Why it matters.** A reasoning model spends its whole answer in the reasoning field, or a provider
filters the text and returns nothing. The user gets an empty reply, and after file changes with a
passing check the turn can be recorded as done.

**Recommended fix.** In `answered`, treat "no text and no tool calls" like the cut-off case: add one
short system note asking for the answer and go round again. The loop's existing step budget bounds it.
No new state is needed.

**How to prove the fix.** A work-loop test with a scripted model whose first reply has empty text and no
tool calls and whose second reply is a real answer. Today the turn ends with an empty answer. After the
fix the answer is the second reply.

### 5. A tool call cut off at the output limit is not treated as cut off

**What is wrong.** The cut-off check only runs when there are no tool calls. When the model hits the
output limit in the middle of writing a tool call (the usual case when it writes a large file), the
half-written arguments go to the parser, which tells the model its JSON is not valid. The model is told
the wrong cause and tends to send the same too-long call again.

**Evidence.**

- `session_work.rb:189`
  `return cut_off(state, entry, update) if calls.empty? && projection.fetch('finish_reason') == 'length'`
- `gems/tamoz-harness/lib/tamoz/harness/tool_calls.rb:37-38`
  `rescue JSON::ParserError => e` → `error: "tool arguments are not valid JSON: ..."`

Reproduction output:

```
converse: tool call cut off at token limit => finish=length args="{\"path\":\"a.txt\",\"content\":\"hal"
```

**Why it matters.** The agent tries to write a long file in one call. Each attempt is cut at the same
place and answered with "not valid JSON". The steps burn until the loop budget ends the turn.

**Recommended fix.** Drop `calls.empty? &&` from the check, so any answer with finish reason `length`
gets the existing cut-off note and no half-written call is run. If the note text in the prompt pack only
speaks about text answers, add one sentence telling the model to write in smaller parts.

**How to prove the fix.** A work-loop test whose scripted reply has finish reason `length` and one tool
call with truncated arguments. Today the next message to the model is a tool error about invalid JSON.
After the fix it is the cut-off note.

### 6. "Prompt too long" is recognised only on HTTP 400

**What is wrong and evidence.** `episode_model_transport.rb:233`
`window = status.to_s == "400" && body.match?(CONTEXT_WINDOW_PATTERN)`. The work loop has a recovery step
for exactly this error (`session_work.rb:176-178`, `window_exceeded?` → `overflow`). A provider that sends
the same words with 413 or 422 skips it. Reproduction: `413 prompt is too long => model_call/http_failure status=413`.

**Why it matters.** The turn fails instead of shrinking the context and going on.

**Recommended fix.** Match the pattern on any 4xx status. **Proof:** the reproduction line above must end
in `context_window_exceeded`.

### 7. Cost is always zero; cached and reasoning tokens are dropped on the episode path

**Evidence.** `episode_model_transport/wire.rb:63`
`ModelCall::Usage.of(input_tokens: input.to_i, output_tokens: output.to_i, cost_microunits: 0)`. Only
`prompt_tokens` and `completion_tokens` are read (`wire.rb:59-60`). The wire contract has fields for cached
input tokens, reasoning tokens and a cost limit (`max_cost_microunits`).

**Why it matters.** A cost limit sent by the caller can never trip, and the usage record says nothing about cache hits.

**Recommended fix.** Either read the cached and reasoning counts the provider already returns, or say
plainly in the contract that cost is not measured. Do not build a price table now; that belongs in a future plan.
**Proof:** a response with `prompt_tokens_details.cached_tokens` must show a non-zero cached count in the receipt.

### 8. The token estimate is bytes divided by 4 (suspected)

**Evidence.** `gems/tamoz-context-engine/lib/tamoz/context_engine/token_meter.rb:9,30`
`BYTES_PER_TOKEN = 4` and `(Tamoz::Core.jcs(value).bytesize / BYTES_PER_TOKEN) + MESSAGE_OVERHEAD`. The same
rule is in `gems/tamoz-agent-session/lib/tamoz/agent/work_memory.rb:117`.

**Why it may matter.** Bytes are a better base than characters, and the meter corrects itself with the
provider's own count after the first answer. But for Chinese or Japanese text (3 bytes per character,
often about one token per character) the first estimate may be low. I did not measure this. It only
matters on the first request of a series or after a large paste.

**Recommended fix.** None until measured. **Proof:** compare the estimate with a provider-reported count for one Arabic and one Chinese page.

### 9. Small leftovers

- `episode_model_transport.rb:206`: `SocketError, SystemCallError` in this `rescue` cannot be reached (see finding 2). Remove.
- `episode_model_transport/wire.rb:57,63` uses `ModelCall::Usage`, but `episode_model_transport.rb:3-8` does not
  require `tamoz/agent/model_receipt`, where it is defined. Loading the transport alone and calling `call` gave
  `NameError: uninitialized constant ...Wire::ModelCall` in my script. It works in the app only because another
  file loads it first. Add the one `require`.
- A provider error keeps only a digest and a size of the error body (`errors.rb:60-66`). That is safe for
  secrets, but the operator never sees the provider's reason ("insufficient balance", "model not found").
  Worth a short, bounded, redacted excerpt in the log, not in the journal. Not built here: decide first.

## What is good here

- Identity is built from the request. The request is frozen canonical bytes and its digest is the key
  (`episode_model_call.rb:55-60`, `session_effects.rb:298-306`). A retry inside the transport re-sends the same bytes.
- No API key reaches an error, the journal, or `inspect` (`episode_model_transport.rb:84-87`, `errors.rb:60-66`).
- The random session header for the OpenCode route is not part of the configuration digest
  (`episode_model_transport.rb:328-339`), so it does not change the effect identity.
- A route that is not in the window table refuses instead of guessing a window (`model_client_factory.rb:52-61`).
  Each table entry records its source and the date it was checked.
- Invalid tool-call arguments and unknown tool names are told to the model, never run (`tool_calls.rb:27-39`).
- A text answer cut off at the output limit is caught on both paths (`episode_model_call.rb:124`, `session_work.rb:189`).
- Requests are not streamed, so there is no half-received answer to handle; a user stop abandons the call
  in flight through the stop mechanism (`session_effects.rb:131-136`).

## Not checked

- I did not read the summary tables of reports 01, 02 and 08 as asked; I only searched all earlier reports
  for the retry and status terms and found no overlap.
- `episode_nodes.rb` (830 lines), `deliberation.rb`, `plan.rb`, `model_call_projection.rb`, `model_credentials.rb`,
  `.agent/rules/context.md`: not read.
- Prompt-cache friendliness (what sits before the stable part of the prompt): not checked beyond a search
  for clock and random values in the context engine and harness, which found none.
- Provider selection and fallback in `model_client_factory.rb`: only the window and timeout lines were read.
- Whether any model call skips the effect journal: searched once for direct calls to the client
  (`generate`, `converse`, `transcribe`, `speak`). The reasoning calls all sit inside `EffectDispatcher.run`
  (`session_effects.rb:57,109,126`, `runtime.rb:679`, `memory/consolidation.rb:168-177`, `episode_model_call.rb:74-90`).
  Two kinds of direct call remain: the start-up checks (`cli_start_checks.rb:56,103,115`), which are a ping, and
  speech out (`cli_comms_shared.rb:104`), which report 11 says is left out of the journal on purpose. I did not
  read each surrounding method in full, so treat this as a first pass.
- The witness gateway mode, transcription and speech calls: read but not tested.
- The turn-level results in findings 1, 2, 4 and 5 come from reading the session code; only the transport
  behaviour was run.
- Stale entries in the window table: the two entries I saw were checked on 2026-09-30 and 2026-11-24; I did not verify the numbers.
