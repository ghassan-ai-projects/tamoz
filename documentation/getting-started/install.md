# Installing and running Tamoz

Tamoz is a Ruby-native durable agent framework. This page gets a working
installation up and runs the agent against a workspace — first read-only, then
with a reviewed change loop. Read [`../limitations.md`](../limitations.md)
before you build on any of it.

Current version: `1.0.0.rc.1` (pre-release).

Every command on this page is checked against the real surface by
`test/documentation_surface_test.rb`: the CLI flags and subcommands shown here
must exist, and the gem list must match what the repository actually packages.

## Requirements

| Requirement | Value |
|---|---|
| Ruby | `>= 3.3, < 5.0` as declared by the gemspecs and the `Gemfile`; the repository pins `3.3.11` in `.ruby-version`, and CI runs only that version |
| Bundler | the version in `Gemfile.lock`'s `BUNDLED WITH` |
| SQLite | via the `sqlite3` gem (`~> 2.9`); no server to run |
| Model access | the explicit provider matrix in [model-providers.md](../reference/model-providers.md) |
| Locale | either a UTF-8 locale or `LC_ALL=C` — both are gated by local `rake ci_full` runs, not in CI |

The documented commands assume `rbenv exec` (the repository pins Ruby `3.3.11`
in `.ruby-version`). The system Ruby on macOS (/usr/bin/ruby) is too old —
install and use a version-managed Ruby such as rbenv before running anything
below.

## From the repository

```bash
git clone https://github.com/ghassan-ai-projects/tamoz.git
```

```bash
cd tamoz && rbenv exec bundle install
```

```bash
rbenv exec bundle exec rake ci
```

`rake ci` runs design validation, a `ruby -wc` syntax pass over every source
file, and the fast test set. It must be green before you trust anything else
on this page.

## The thirty-two gems

Tamoz is a monorepo of independently publishable gems. Each one installs and
runs with only its declared dependencies — proven per gem by
`test/packaging_test.rb`, which installs each into its own `GEM_HOME` and runs a
named example task in a clean subprocess.

| Gem | What it is | Depends on |
|---|---|---|
| `tamoz-core` | Shared values, context, secrets, codec | stdlib, Zeitwerk |
| `tamoz-cancellation` | Cancellation token, signal trap, process-group primitives, interruptible sleep | `tamoz-core` |
| `tamoz-concurrency` | Bounded pools, stream sink, event stream, drain base class | `tamoz-cancellation`, `tamoz-core` |
| `tamoz-graph` | Deterministic graph execution and durability contracts | `tamoz-core`, `tamoz-cancellation`, `tamoz-concurrency`, Zeitwerk |
| `tamoz-scheduler` | Schedule/occurrence values and the store contract | `tamoz-core` |
| `tamoz-stream` | Channels, envelopes, Situations, action boundary | `tamoz-core`, `tamoz-cancellation`, gRPC, protobuf |
| `tamoz-comms` | Channel values, admission policy, rendering, transport and store contracts | `tamoz-core` |
| `tamoz-comms-gateway` | Long-running gateway and delivery drainer over injected Comms seams | `tamoz-comms`, `tamoz-core` |
| `tamoz-approval` | Approval/permission policy owner: decisions, grants, policy-as-data | `tamoz-core` |
| `tamoz-telegram` | Telegram Bot API transport adapter | `tamoz-comms` |
| `tamoz-talk` | Browser talk channel transport (voice and text) | `tamoz-comms`, `tamoz-core` |
| `tamoz-observability` | Signal catalog, derived correlation, Signal value, Recorder contract | `tamoz-core`, `tamoz-concurrency` |
| `tamoz-otel` | Optional governed OTLP/HTTP exporter | `tamoz-observability`, `tamoz-concurrency` |
| `tamoz-sqlite` | The durable adapter: checkpoints, inbox, effects, leases | `tamoz-graph`, `tamoz-scheduler`, `tamoz-stream`, `tamoz-approval`, `sqlite3` |
| `tamoz-skills` | Portable Agent Skills: the inert compiler, the catalog, content-addressed identity | `tamoz-core` |
| `tamoz-tools` | The workspace toolbox and the skill tools | `tamoz-core`, `tamoz-cancellation`, `tamoz-skills` |
| `tamoz-context-engine` | Context-window management for agent loops: frozen request header, append-only surface, spill, pruner, compaction, cache accounting | `tamoz-core` |
| `tamoz-harness` | The coding-harness protocol: prompt pack, persona and preferences, project guidance, living plan, tool-call parsing, loop budgets, finish contract | `tamoz-context-engine`, `tamoz-core`, json_schemer |
| `tamoz-research` | The rules of a deep-research run: plans, waves, cited sources checked against the pages read, the ledger and stop rule, the report and run folder | `tamoz-core` |
| `tamoz-mcp` | Governed MCP client/host | `tamoz-core`, `tamoz-cancellation`, the official MCP SDK, faraday |
| `tamoz-mcp-websearch` | Governed operator-side websearch egress adapter | `tamoz-mcp`, `tamoz-core`, nokogiri |
| `tamoz-agent-kernel` | The deliberation substrate: records, receipts, plan/review/execute/verify engine, effect seam, request routes and projections | `tamoz-core`, `tamoz-tools`, net-http |
| `tamoz-agent-capabilities` | The sealed capability catalog: bindings over toolbox/skills/MCP/browser/database sources, child-task dispatch | `tamoz-agent-kernel`, `tamoz-core`, `tamoz-mcp`, `tamoz-tools` |
| `tamoz-agent-memory` | The durable memory vertical: `Memory::Engine`, admission/retrieval/consolidation/lifecycle, wisdom, behavior transitions | `tamoz-agent-kernel`, `tamoz-core`, `tamoz-sqlite`, `tamoz-tools` |
| `tamoz-agent-healing` | Bounded self-healing: typed failure model, classification, rules, reviewed remediation protocol | `tamoz-agent-kernel`, `tamoz-tools`, `tamoz-core` |
| `tamoz-agent-profile` | Trusted profiles: document/authority/egress/check-spec validation, secure files, adoption/transition registries | `tamoz-agent-kernel`, `tamoz-core` |
| `tamoz-agent-session` | The durable deliberation session: versioned records, planning context, graph nodes, effects, routing, adaptive machinery, the coding work loop | `tamoz-agent-kernel`, `tamoz-agent-capabilities`, `tamoz-agent-memory`, `tamoz-agent-profile`, `tamoz-agent-healing`, `tamoz-harness`, `tamoz-research`, `tamoz-context-engine`, `tamoz-cancellation`, `tamoz-core`, `tamoz-graph`, `tamoz-tools` |
| `tamoz-agent-improvement` | Bounded self-improvement: candidate provenance, heuristic generator, paired evaluation reports, human-gated lifecycle, promotion/rollback | `tamoz-agent-kernel`, `tamoz-agent-memory`, `tamoz-research` |
| `tamoz-agent-cli` | The `tamoz` executable: worker/schedule/profile/session/comms command groups over the runtime | `tamoz-agent`, `tamoz-agent-session`, `tamoz-agent-capabilities`, `tamoz-comms-gateway`, `tamoz-research`, `tamoz-skills`, `tamoz-cancellation`, `tamoz-concurrency` |
| `tamoz-agent` | The deliberative agent runtime (library) | `tamoz-agent-session`, `tamoz-agent-improvement`, `tamoz-agent-healing`, `tamoz-agent-profile`, `tamoz-agent-capabilities`, `tamoz-agent-memory`, `tamoz-agent-kernel`, `tamoz-cancellation`, `tamoz-concurrency`, `tamoz-skills`, `tamoz-tools`, `tamoz-graph`, `tamoz-sqlite`, `tamoz-comms`, `tamoz-approval`, `tamoz-observability` |
| `tamoz-evals` | Artifact schemas, canonical digests, verification and release evidence | `tamoz-core` (development/release only) |
| `tamoz-evals-runner` | Evaluation harnesses, scorecards, treatments and benchmarks with explicit external inputs | `tamoz-agent`, `tamoz-agent-capabilities`, `tamoz-agent-cli`, `tamoz-agent-healing`, `tamoz-agent-improvement`, `tamoz-agent-kernel`, `tamoz-agent-memory`, `tamoz-agent-profile`, `tamoz-agent-session`, `tamoz-comms`, `tamoz-core`, `tamoz-evals`, `tamoz-graph`, `tamoz-mcp`, `tamoz-sqlite`, `tamoz-tools`, base64 |

`tamoz-evals` is the verifier-only development/release gem. The
`tamoz-evals-runner` gem owns scorecards, treatments, and benchmarks and accepts
explicit external input manifests; no production gemspec may depend on either
evaluation gem.

## Running the agent

Read-only is the default. Nothing is written without `--allow-changes`, and
nothing is written without an approval you granted.

```bash
export OPENAI_API_KEY="..."
```

For another provider, name both the provider and model (`--provider deepseek
--model deepseek-flash`). The provider's credential remains in its normal
environment variable.

```bash
rbenv exec bundle exec tamoz --model gpt-5-mini --root . "Explain the persistence boundary"
```

To let it change files, opt in and configure the check it must satisfy. The
model can choose to run `test`; it can never alter that command's arguments.

```bash
rbenv exec bundle exec tamoz --root . --allow-changes --check 'test=rbenv exec bundle exec rake test' "Fix the failing test"
```

The fused request router is opt-in while its qualification corpus is being
built. Use `--experimental-routing` for self-contained questions and short
writing requests; it falls back to the standard reviewed workflow for work,
current-state, or ambiguous requests. A direct response is reported as
`responded`, not as verified task completion.

Use `--shadow-routing` to record a route decision while retaining the standard
reviewed workflow; shadow records contain route, outcome, call count, and a
bounded disagreement reason, never the candidate answer.

### Durable sessions

Pass `--session-dir` and the turn becomes a durable thread: it survives
`kill -9`, resumes from its last committed barrier, and reconciles an
interrupted effect from proven state instead of guessing.

```bash
rbenv exec bundle exec tamoz --session-dir ~/.tamoz/sessions --session fix-parser --root . ask "Fix the parser"
```

```bash
rbenv exec bundle exec tamoz --session-dir ~/.tamoz/sessions list
```

The interactive subcommands drive one thread while you watch it.

| Subcommand | What it does |
|---|---|
| `ask` | Start a new turn on a thread |
| `code` | Start a coding turn in the tool-calling work loop (needs `--allow-changes` or a profile, and a route with a known context window; see [the coding guide](../guides/coding.md)) |
| `investigate` | Start a read-only investigation turn: the operator's probes (`sources.probes`), then a findings report whose every finding cites a probe that answered; proposals are not executed |
| `deep-research` | Research a question on the web: Tamoz shows a research plan first, then research subagents search and read pages, and a cited report is saved in the workspace's `research/` |
| `probes` | Validate and list the operator's probe catalog without starting any MCP server |
| `skills` | List, show, check against the authoring bar, or locate (`path`) the skills that `--skills DIR` and `--bundled-skills` load; `new` scaffolds a skill, `create --from-session` drafts one from a verified thread, `promote` installs a staged candidate on a named person's approval. `--skill NAME` on `code` / `investigate` loads one before the first model call. See [the operator guide](../guides/agent-operator.md) |
| `memory` | List, show, forget, or consolidate what durable memory holds for this workspace (needs `sources.memory` in the runtime config) |
| `resume` | Answer the approvals or questions a paused thread is waiting on |
| `continue` | Drive a paused thread forward without new input |
| `list` | Show every thread in the session directory |
| `show` | Render one thread's state, plan digest, receipts and outcome |
| `follow-up` | Queue another turn behind the current one |
| `redirect` | Replace the goal of an in-flight turn |
| `cancel` | Route a thread to a terminal cancellation |
| `resolve` | Record a human decision about an `:unknown` effect |
| `reset` | Clear a thread's episode context; audit history stays |
| `compact` | Summarize and pin the transcript behind verified digests |
| `usage` | Show the thread's budget and accounting projection |
| `context` | Show which layers make up the model-visible frame |
| `think` | Set the per-thread reasoning depth (`low`, `medium`, `high`) |
| `verbose` | Set the per-thread answer verbosity (`quiet`, `normal`, `detailed`) |
| `profile` | Preview, import, list, show and activate trusted profiles |

Add `--json` to any of them for a newline-delimited JSON event stream, and
`--non-interactive` to fail instead of prompting.

See [`sessions.md`](sessions.md) for the full multi-turn workflow.

## Running unattended

The unattended subcommands work against an operator-owned **runtime directory**
rather than a session directory. One directory holds the configuration, the
trusted profiles, and a single SQLite database containing the schedules, the
request inboxes and the checkpoints.

| Subcommand | What it does |
|---|---|
| `setup` | Create or update the runtime: its workspace, models and chat profile |
| `channel` | `channel add telegram` pairs a bot; `channel add talk` adds the browser talk page and its private link. Every channel serves the runtime's one chat profile |
| `start` | Checks every channel and model with one real call, then runs one gateway per channel and one worker, supervised; prints the talk link |
| `service` | `install --env-file F` writes and loads one launchd job per gateway and one for the worker (macOS); `status` and `uninstall` |
| `queue` | Submit a task durably (`add`), list pending work (`list`), follow changes (`changes`), cancel (`cancel`) |
| `worker` | Run the foreground worker that executes queued and scheduled work |
| `status` | Report pending work, capability sources and safety counters |
| `result` | One request's state, end reason, answer, report or declared result, usage and digest |
| `backup` | Write a consistent copy of the runtime database |
| `schedule` | `add`, `list`, `show`, `pause`, `resume`, `remove`, `run-now`, `occurrences` |
| `approve` | Grant (or `--deny`) a paused approval so its occurrence can resume |
| `observe` | Tail the local journal, render metrics, or run the redaction self-test |
| `trace` | Reconstruct the journal view for one thread from durable correlation identity |
| `diagnose` | Read-only findings about this runtime from its durable record and journal health |
| `explain` | The decision record of one thread or request: effects, attempts, approvals |
| `postmortem` | Write a Markdown + JSON postmortem of a window, optionally with a model analysis |
| `mcp` | Serve Tamoz's read-only stdio MCP server (`observe_diagnose`, `observe_timeline`, `observe_explain_turn`) for probes |
| `comms` | The channel surface: `serve`, `list`, `pair`, `delivery resolve`, `doctor` (below) |
| `improve` | Mine an operator trajectory corpus for one candidate heuristic (generation only; never promotes) |

```bash
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz setup --workspace .
```

```bash
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz queue add --task "Summarise the test suite"
```

```bash
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz schedule add --id health --interval 3600 --task "Report repository health"
```

`worker` is an ordinary foreground process. It writes JSON events to stdout,
exits 0 on `SIGINT`/`SIGTERM` after finishing the turn in hand, and holds no PID
file — so launchd, systemd, Docker or runit supervise it the way they supervise
anything else. Tamoz does not ship a daemon manager.

```bash
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz worker --json
```

`--once` drains everything available and exits, which is what you want from cron
or from a test. `--concurrency N` bounds how many threads are worked in parallel;
one thread is never worked by two workers at once, because each claim takes a
fenced lease.

### Observability

Workers write bounded, rotating signal journals under the runtime directory. The
journal is observer-only and does not share the SQLite writer path.

```bash
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz observe tail --follow --json
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz observe metrics --format prometheus
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz observe doctor --json
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz trace THREAD --json
```

Tamoz can also diagnose itself from its durable record, read-only. `diagnose`
runs the rules in `gems/tamoz-observability/diagnosis/rules.yaml` over the
record and the journal's drop counts; `explain` shows one turn's decision
record; `postmortem` writes a report of a window. See
[`observability-ops.md`](../operations/observability-ops.md#self-diagnosis).

```bash
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz diagnose --since 24h
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz explain THREAD --json
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz postmortem --title "Provider outage" --out ~/.tamoz/postmortems
```

Content capture is disabled by default. Signals carry a policy digest and a digest/size
pair for omitted content. `tamoz-otel` is optional; its exporter refuses redirects,
non-HTTPS endpoints, proxy environment variables, and private destinations unless the
operator explicitly opts into local delivery.

A worker never answers a question on your behalf. Work that needs an approval
pauses durably and is reported by `status`; being headless is not a reason to
proceed.

```bash
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz status --json
```

The runtime directory carries unattended authority, so Tamoz refuses to use one
that is readable or writable by group or others.

### Capability sources

An operator turns on what Tamoz ships, in `config.yaml`. Nothing else can:
neither the workspace, nor model output, nor a skill, nor MCP metadata.

```yaml
sources:
  skills:
    enabled: true
    root: skills          # relative to the runtime directory
    bundled: true         # also load the skills Tamoz ships
  memory:
    enabled: true
    tenant: acme
    owner: alice
```

Skills are the clearest case. A skill body is INSTRUCTIONS the agent will follow,
so the skills root must live outside the workspace — pointing it inside the tree
being worked on is refused, not quietly ignored. Enabling skills changes the tool
catalog, so the profile's pinned digests must be recomputed; the digest is
authority and re-pinning is a deliberate act.

`tamoz status --json` reports both `capability_sources` (what the operator asked
for) and `capability_catalog` (what the agent can actually dispatch). They differ
whenever a source is configured but not yet wired, which is a state you should be
able to see rather than infer.

Memory scopes its namespace by `tenant` and admits episodes under `owner`, both
from operator configuration and never from a task, a model or the workspace.
Memory is evidence the agent may read; it never alters policy.

### Telegram channel setup

Channels are a sibling of `sources:` — they are user surfaces, not capabilities
the model can call. The config carries a strict `channels:` mapping.

The short path is `tamoz --runtime-dir ~/.tamoz setup --workspace PATH` and
`tamoz --runtime-dir ~/.tamoz channel add telegram --env-file .env` once, then
`tamoz --runtime-dir ~/.tamoz start --env-file .env` — and needs
only the bot token and one provider key. The full channel walkthrough — creating the bot, authenticating it, collecting
the allowlist, configuring the surface, and running the gateway and worker — is
in [`../guides/telegram.md`](../guides/telegram.md). The gateway holds the bot
token and never constructs a session, loads a model credential, or opens a file
under the workspace root. Installations without the `tamoz-telegram` gem still
run the agent and report a typed missing-adapter error for `tamoz comms serve`.

An MCP server is a supervised subprocess, so its configuration is explicit and
nothing is inferred from the environment:

```yaml
sources:
  mcp:
    enabled: true
    servers:
      - id: notes
        command: /usr/bin/ruby
        arguments: [/opt/notes-mcp/server.rb]
        env_allowlist: [PATH, HOME]
        read_only_tools: [search_notes]
  websearch:
    enabled: true
    command: /opt/websearch/adapter
    env_allowlist: [PATH, HOME]
```

Websearch is not a separate mechanism: it is an MCP server whose id is the
reserved `websearch`, which is what keeps it one of the four closed-world sources
rather than a fifth. A generic server may not claim that id.

Websearch is intentionally off unless `sources.websearch.enabled: true` is
present in the operator configuration. With no enabled websearch source, the
agent has only its configured local capabilities and must refuse to present
current internet facts as verified.

Three rules hold for every server. The catalog is **pinned** at construction, so
a server that grows a tool later cannot silently widen what the agent may do.
Risk classification is **operator policy**: a server describes its tools but does
not get to say how dangerous they are, and any tool not named in
`read_only_tools` is treated as unknown-effects. And the server's working
directory is never the agent's workspace, so it cannot run inside the tree under
repair.

Wired today: **skills**, **memory**, **MCP** and **websearch**. Streaming input
is NOT reachable from the worker — see [`../limitations.md`](../limitations.md).

### Budgets

A profile can put a ceiling on unattended work:

```yaml
budgets:
  model_calls: 40
  wall_clock_seconds: 900
```

These two are ENFORCED, and enforced by the worker rather than by the run itself:
model calls are counted from the effect journal, wall clock from the occurrence
record the worker opened at claim time. Neither number is reachable from a task,
model output or a workspace file, so a run cannot widen its own ceiling.

Exhaustion is terminal for that occurrence: it stops, records a durable
`budget_exhaustions` entry visible in `tamoz status --json`, and does not resume
on the next poll. Raising the ceiling and re-queueing is the deliberate way to
continue.

The other budget keys (`cost_usd`, `input_tokens`, `output_tokens`, `steps`) are
recorded and pinned but NOT enforced — see [`../limitations.md`](../limitations.md).

### What may run without you

A trusted profile can add an `unattended` section. It is a separate axis from
`tools`: `tools.allowed` is what the agent may ever do on this project, and
`unattended` is what a worker may do with nobody watching.

```yaml
tools:
  allowed: [list_directory, read_file, search_text, apply_patch]
unattended:
  read_only: [list_directory, read_file, search_text]
  reconcilable: [apply_patch]
  forbidden: []
```

Anything the section does not preauthorize pauses durably and waits for a human,
even though no human is present — that is the whole point. `forbidden` wins over
every other list, so a tool named there can never run unattended regardless of
what else claims it. A profile with no `unattended` section preauthorizes
nothing.

Because the two situations have different tool surfaces, a profile that is used
unattended pins a second digest, `policy.unattended_catalog_digest`, alongside
`policy.tool_catalog_digest`. A session whose catalog matches neither is refused.

```bash
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz approve REQUEST_ID
```

Approval records a decision; it does not execute anything. The worker picks the
decision up on its next pass and resumes the same occurrence. An approval answers
exactly one occurrence and never carries to the next.

## Trusted profiles

A profile stores project authority OUTSIDE the repository being worked on, so a
file in an untrusted checkout can suggest configuration but never become
executable authority. It pins the canonical root, the named checks, the model
roles, the budgets and a policy digest.

```bash
rbenv exec bundle exec tamoz profile preview ./tamoz.suggested.yml
```

```bash
rbenv exec bundle exec tamoz profile import ./tamoz.suggested.yml
```

An imported profile is inert until you activate it, and a changed profile
re-prompts rather than silently taking effect on an existing thread.

See [`../reference/config.md`](../reference/config.md) for the configuration
reference.

## Verifying a release candidate

```bash
rbenv exec ruby script/release_rehearsal --input-manifest /absolute/path/to/runner-input.json
```

This clones the current commit into a temporary directory, provisions the
pinned toolchain, installs offline, runs the full gate in both locales, runs the
scorecard, installs every packaged gem in isolation, exercises durable
restore/resume, and writes [`../../docs/RELEASE_REHEARSAL.md`](../../docs/RELEASE_REHEARSAL.md).

```bash
rbenv exec bundle exec ruby script/generate_requirements_audit --jobs 4
```

This runs every named test in the requirements manifest and regenerates
[`../../docs/REQUIREMENTS_AUDIT.md`](../../docs/REQUIREMENTS_AUDIT.md). A row is `pass` only because
its test executed and passed in that run.

## Next reads

- [`quickstart.md`](quickstart.md) — the ten-minute golden path.
- [`sessions.md`](sessions.md) — durable multi-turn sessions and exit codes.
- [`../reference/cli.md`](../reference/cli.md) — every subcommand and flag.
- [`../reference/config.md`](../reference/config.md) — environment variables, profiles, runtime directory.
- [`../limitations.md`](../limitations.md) — measured gaps and non-goals.
