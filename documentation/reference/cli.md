# CLI reference

The `tamoz` executable is the whole operator surface — one CLI, one reference
application. It has two shapes: a one-shot form for a single task, and a
subcommand form for durable sessions and unattended operation.

Current version: `1.0.0.rc.1` (pre-release).

## Invocation forms

```text
tamoz [global-options] [subcommand] [options] [ARGS]
tamoz [options] TASK
```

The one-shot form runs a single task and exits:

```bash
rbenv exec bundle exec tamoz --root . "Explain the persistence boundary"
```

With `--session NAME`, the one-shot form routes through the durable `ask` path
on that thread.

## Global options

| Flag | Meaning |
|---|---|
| `--profile PROFILE` | Trusted profile path or id (durable sessions) |
| `--model MODEL` | OpenAI-compatible model identifier |
| `--provider PROVIDER` | Model provider (default: `openai`) |
| `--root PATH` | Workspace root (default: current directory) |
| `--session-dir PATH` | Durable session directory |
| `--runtime-dir PATH` | Operator runtime directory (worker, queue, schedule) |
| `--session NAME` | Thread name (default: generated) |
| `--allow-changes` | Enable reviewed and approved workspace changes |
| `--experimental-routing` | Use the experimental fused request router |
| `--shadow-routing` | Record routing decisions while using the standard workflow |
| `--work-routing` | Serve worker and chat turns with the tool-calling work loop |
| `--guidance FILE` | Project guidance file for the work loop, e.g. `AGENTS.md` (repeatable, workspace root only) |
| `--check NAME=COMMAND` | Configure a named verification command |
| `--research-budgets FILE` | Narrow deep-research budgets for the turn from a JSON override — it may only lower the shipped ceilings and depth defaults, and is validated before anything runs |
| `--json` | Emit newline-delimited JSON events |
| `--non-interactive` | Fail instead of prompting |
| `--version` | Print the Tamoz version |
| `-h`, `--help` | Show help |

`--json` and `--help` are also accepted after a subcommand, so `tamoz worker
--json` works without remembering which side of the subcommand the flag belongs
on. Run `tamoz <subcommand> --help` for a subcommand's own options.

Where the rest of the line is the task (`ask`, `code`, `investigate`,
`deep-research`, `follow-up`, `redirect` and the one-shot form), options go
before the verb. An option that `tamoz --help` lists, written after it (`--json`,
`--model=NAME`), is a usage error, not task text; any other word, `--force`
included, stays task text. `--help` or `-h` as the first word after one of
those verbs prints the global help and exits 0 before anything else is checked
or started; `-h` later in the task is task text. Text after a bare `--` is always
task text, with or without a verb:
`tamoz ask -- --help means what?`.

## Interactive subcommands

Work you are watching, against a session directory.

| Subcommand | Purpose | Key options |
|---|---|---|
| `ask` | Start a new turn on a thread | `TASK` (positional) |
| `code` | Start a coding turn in the durable tool-calling work loop; needs `--allow-changes` or a profile, and a known context window (profile role `normalized_settings.context_window`, `TAMOZ_CONTEXT_WINDOW`, or the route's recorded window). See [the coding guide](../guides/coding.md) | `TASK` (positional) |
| `investigate` | Start a read-only investigation turn in the work loop: the operator's probes (`sources.probes`), then a findings report whose every finding cites a probe that answered; proposals are not executed; refuses `--allow-changes`. See [the investigation guide](../guides/investigation.md) | `TASK` (positional); `--json` before the verb |
| `deep-research` | Start a read-only deep-research turn: the research plan is shown and answered (go, changes, or stop) before any search; research subagents search and read pages through `sources.websearch`; the cited report and its run folder are saved under the workspace's `research/`; refuses `--allow-changes`. See [the deep-research guide](../guides/deep-research.md) | `QUESTION` (positional); `--json` before the verb |
| `probes` | Validate and list the operator's probe catalog without starting any MCP server | `--json` |
| `skills` | `list`, `show NAME`, `check` (against the authoring bar) and `path NAME` read the skills that `--skills DIR` and `--bundled-skills` load; `new NAME` scaffolds a skill, `create NAME` drafts one from a verified thread, `promote CANDIDATE_DIR` installs a staged candidate on a named person's approval. See [the operator guide](../guides/agent-operator.md) | `--skills DIR`, `--bundled-skills`, `--dir DIR` (new), `--from-session THREAD` (create), `--approver NAME` (promote) |
| `memory` | `list [QUERY]`, `show ID`, `forget ID`, `consolidate`: the operator's view of durable memory in the runtime database (`<runtime-dir>/runtime.sqlite3`), shared with every channel the worker serves, scoped to `--root` when given and otherwise to the runtime's workspace (needs `sources.memory` enabled in the runtime config) | `--runtime-dir`, `--root` |
| `resume` | Answer the approvals or questions a paused thread is waiting on | `THREAD`, `--answer ANSWER`, `--approval-profile NAME`, `--recover` |
| `continue` | Drive a paused thread forward without new input | `THREAD` |
| `list` | Show every thread in the session directory | |
| `show` | Render one thread's state, plan digest, receipts and outcome | `THREAD`, `--transcript N` |
| `follow-up` | Queue another turn behind the current one | `THREAD TASK` |
| `redirect` | Replace the goal of an in-flight turn | `THREAD NEW-TASK` |
| `cancel` | Route a thread to a terminal cancellation | `THREAD`, `--force` |
| `resolve` | Record a human decision about an `:unknown` effect | `THREAD EFFECT_KEY {succeeded\|failed\|abandoned}` |
| `reset` | Clear a thread's episode context; audit history stays | `THREAD` |
| `compact` | Summarize and pin the transcript behind verified digests | `THREAD` |
| `usage` | Show the thread's budget and accounting projection | `THREAD` |
| `context` | Show which layers make up the model-visible frame | `THREAD` |
| `think` | Set the per-thread reasoning depth | `THREAD` {`low`\|`medium`\|`high`} |
| `verbose` | Set the per-thread answer verbosity | `THREAD` {`quiet`\|`normal`\|`detailed`} |
| `profile` | Manage trusted profiles | verbs below |

`resume` answers the pending interrupts of ONE thread; each approval is
resolved through the session's approval engine (an operator deny is a
first-class answer, never an error). `resolve` accepts exactly three statuses:
`succeeded`, `failed`, `abandoned` — `unknown` is the state being resolved out
of and is refused.

### Profile verbs

| Verb | Purpose | Options |
|---|---|---|
| `profile preview PATH` | Validate and render a profile without adopting it | |
| `profile list` | List profiles in the operator profile directory | |
| `profile show ID` | Render one profile | |
| `profile import PATH` | Install a profile into the operator profile directory | `--force` to overwrite |
| `profile activate` | Record a candidate digest transition for a thread | `--thread THREAD --digest DIGEST` |

A repository file such as `.tamoz/suggested-profile.yaml` is evidence only;
`preview`/`import` are the only way it becomes authority.

## Unattended subcommands

Work an operator runs against the runtime directory.

| Subcommand | Purpose | Key options |
|---|---|---|
| `setup` | Create or update the runtime: its workspace, models and chat profile | `--workspace PATH`, `--chat`, `--transcription`, `--vision PROVIDER/MODEL`, `--<role>-credential NAME`, `--<role>-api-base URL` |
| `channel add telegram` | Pair a Telegram bot with you; the channel serves the runtime's chat profile | `--owner TELEGRAM_USER_ID`, `--env-file PATH` |
| `start` | Check every channel and model with one real call, then run one gateway per channel and one worker together; print the talk link | `--env-file PATH` |
| `service install` / `status` / `uninstall` | Run the runtime's gateways and worker as launchd jobs (macOS); install runs `start`'s checks, writes 0600 plists and moves earlier ones to `<runtime>/service-backups/` | `--env-file PATH` (install) |
| `channel add talk` | Add the talk page and its private access token; the channel serves the runtime's chat profile | `--port N`, `--host ADDRESS`, `--allow-host NAME` (repeatable), `--rotate-token` |
| `queue` | Submit a task durably, or list pending work | verbs below |
| `worker` | Run the foreground worker that executes queued and scheduled work | `--once`, `--concurrency N`, `--poll-interval SECONDS` |
| `status` | Report pending work, capability sources and safety counters; `drained` is true when nothing is pending, paused for approval or blocked | `--json` |
| `result` | One request's state, end reason, answer, report or declared result, usage and digest | `THREAD`, `--request ID`, `--json` |
| `backup` | Write a consistent copy of the runtime database; refuses an existing destination | `DEST`, `--timeout SECONDS`, `--json` |
| `schedule` | Manage recurring work | verbs below |
| `approve` | Grant (or deny) a paused approval so its occurrence can resume | `REQUEST_ID`, `--deny` |
| `observe` | Tail the local journal, render metrics, run the redaction self-test | verbs below |
| `trace` | Reconstruct the journal view for one thread | `THREAD`, `--execution ID` |
| `diagnose` | Read-only findings about this runtime (rules in `gems/tamoz-observability/diagnosis/rules.yaml`) | `--since 30m\|24h\|7d`, `--json` |
| `explain` | Decision record of one thread: requests, effects with attempts and failures, approvals | `THREAD`, `--request ID`, `--json` |
| `postmortem` | Write `postmortem-<ms>.md` and `.json` for a window | `--title TEXT`, `--out DIR`, `--since`, `--analysis FILE`, `--json` |
| `mcp` | Run Tamoz's read-only stdio MCP server (`observe_diagnose`, `observe_timeline`, `observe_explain_turn`) for investigation probes | |
| `comms` | The channel surface | verbs below |
| `improve` | Mine an operator trajectory corpus for one candidate heuristic (generation only; never promotes); `improve promote` records a vetted candidate on a human approval | `--corpus DIR`, `--principal ID`, `--json`; promote: `--bundle FILE`, `--approval human:<actor>`, `--actor ID` |

### Chat commands (sent in Telegram)

| Command | Reply |
|---|---|
| `/help [more]` | The short command list, or every command. |
| `/new` | Starts a fresh conversation; earlier messages are no longer used. |
| `/status [r<ref>] [--diagnostic]` | One plain sentence (working, queued, waiting for Approve/Deny, stopping, nothing running); `--diagnostic` prints every state axis. |
| `/cancel [r<ref>]` | Stops every open message in the conversation (or one), replies "Stopping…", and the turn ends with "Stopped." at its next step. |
| `/research <question>` | Starts a deep-research turn: it shows its plan and waits for your reply ("go", changes in words, or "stop"), then researches and writes `report.md`, replying with the summary and the path. |
| `/start <code>` | Pairing: shows the code to read to the operator, or the greeting once paired. |

### Queue verbs

| Verb | Purpose | Options |
|---|---|---|
| `queue add` | Submit a task durably; the same `--request-id` again is one request, different input under it is refused | `--task TASK`, `--profile ID`, `--thread NAME`, `--request-id ID` (needs `--thread`) |
| `queue list` | List pending work | |
| `queue changes` | Every request status change after a cursor, oldest first, with `next` | `--after CURSOR`, `--limit N` |
| `queue cancel` | Stop a queued or running request; it ends as `cancelled_by_user`. A request paused for an approval is refused: deny it with `approve --deny` | `THREAD`, `--request ID` |

Queued and scheduled work is supported on the work route (`--work-routing
worker`). The `--json` documents of `queue`, `result`, `status` and `backup` name their shape in `schema`; see
[machine outputs](machine-outputs.md) for the commands that do.

### Schedule verbs

| Verb | Purpose | Options |
|---|---|---|
| `schedule add` | Add a schedule | `--id ID`, (`--interval SECONDS` or `--at TIME`), `--task TASK`, `--profile ID`, `--thread NAME`, `--max-steps N`, `--max-wall-seconds N` |
| `schedule list` | List schedules | |
| `schedule show ID` | Render one schedule | |
| `schedule pause ID` | Pause a schedule (lifecycle, not definition) | |
| `schedule resume ID` | Resume a paused schedule | |
| `schedule remove ID` | Remove a schedule (tombstone; history retained) | |
| `schedule run-now ID` | Queue the schedule's task immediately | |
| `schedule occurrences ID` | List an occurrence history | `--limit N` |

`--interval SECONDS` and `--at TIME` are mutually exclusive; `--at` takes an
ISO-8601 UTC instant. A schedule only materializes due occurrences into the
ordinary request inbox — there is one execution path, not two.

### Observe verbs

| Verb | Purpose | Options |
|---|---|---|
| `observe tail` | Stream journal entries | `--follow`, `--thread ID`, `--kind KIND`, `--since MS` |
| `observe metrics` | Render derived local metrics | `--format json\|prometheus` |
| `observe doctor` | Run the redaction self-test | |

### Comms verbs

| Verb | Purpose | Options |
|---|---|---|
| `comms serve` | Run the long-polling gateway (one per bot) | `--surface ID`, `--once` |
| `comms list` | Show surfaces, bindings, conversation-to-thread map, outbox state | `--surface ID` |
| `comms doctor` | Named checks for every surface: its channel kind's own (token, bot id, webhook; token file, port), the adapter, the poller lease | |
| `comms pair list` | Show pending pairing codes and active bindings | |
| `comms pair approve CODE` | Approve one pairing code | |
| `comms pair revoke ID` | Revoke a correspondent binding | |
| `comms delivery resolve ID STATUS` | Resolve an `:unknown` delivery | `STATUS` = `succeeded` or `failed` |

`comms serve --once` does a single poll/drain pass and reports each surface's
outcome as JSON. `comms doctor` checks runtime permissions, then for each
surface its adapter, its channel kind's own checks (Telegram: token, bot id,
webhook; talk: token file, port) and the poller lease — each failure named,
exit 1.

## Exit codes

| Code | Meaning |
|---|---|
| `0` | OK — turn completed and verification satisfied (a direct response also exits 0) |
| `1` | Fatal error (`tamoz: ...`), or a failed turn |
| `2` | Incomplete — verification not satisfied |
| `3` | Paused — waiting on an approval, a question, or a blocked effect |
| `64` | Usage error — bad arguments (`Try 'tamoz --help'.`) |
| `130` / `143` | Interrupted by `SIGINT` / `SIGTERM` |

## Next reads

- [`../getting-started/install.md`](../getting-started/install.md) — installation and examples.
- [`../getting-started/sessions.md`](../getting-started/sessions.md) — the session workflow.
- [`config.md`](config.md) — environment variables and the runtime directory.
- [`../operations/operations.md`](../operations/operations.md) — recovery and channel operations.
