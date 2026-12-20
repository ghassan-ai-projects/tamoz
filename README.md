# Tamoz

Tamoz is a Ruby-native durable agent framework for checkpointed, interruptible,
observable, and evaluation-governed AI workflows.

An agent turn is a graph run over a SQLite-backed checkpoint store. It survives
`kill -9`, resumes from its last committed barrier, and reconciles an
interrupted side effect from proven state rather than guessing. Nothing acts
without a reviewed plan bound to its digest, and nothing changes a file without
an approval you granted.

**This is a release candidate** (`1.0.0.rc.1`, the first 1.0 release candidate). Read
[`documentation/limitations.md`](documentation/limitations.md) before building
on it — it lists, with evidence, what Tamoz does not do.

## The gems

| Package | Responsibility | Runtime dependencies |
|---|---|---|
| `tamoz-core` | Shared values, context, secrets, canonical digests, the durable-circuit engine, legacy sentinels | stdlib, Zeitwerk |
| `tamoz-cancellation` | The cancellation token plus OS-signal traps, process-group primitives, interruptible sleep | `tamoz-core` |
| `tamoz-concurrency` | Bounded pools, stream sink, event stream, the shared-budget drain base class | `tamoz-cancellation`, `tamoz-core` |
| `tamoz-graph` | Deterministic checkpointed graph execution and durability contracts | `tamoz-cancellation`, `tamoz-concurrency`, `tamoz-core`, Zeitwerk |
| `tamoz-scheduler` | Schedule and occurrence values, the store contract (never executes work) | `tamoz-core` |
| `tamoz-stream` | The supervised gRPC episode worker and the Situation boundary | `tamoz-cancellation`, `tamoz-core`, gRPC, protobuf |
| `tamoz-sqlite` | The durable adapter: checkpoints, request inbox, effect journal, leases, schedules, comms | `tamoz-graph`, `tamoz-scheduler`, `tamoz-stream`, `tamoz-approval`, `sqlite3` |
| `tamoz-skills` | Portable Agent Skills: the inert compiler, the catalog, content-addressed identity, the authoring bar, staged candidates, and the bundled `evidence-audit` and `skill-authoring` skills | `tamoz-core` |
| `tamoz-tools` | The workspace toolbox, the skill tools, the capability host | `tamoz-cancellation`, `tamoz-core`, `tamoz-skills` |
| `tamoz-context-engine` | Context-window management for agent loops: frozen request header, append-only surface, spill, pruner, compaction, cache accounting | `tamoz-core` |
| `tamoz-harness` | The coding-harness protocol: prompt pack, persona and preferences, project guidance, living plan, tool-call parsing, loop budgets, finish contract, declared result kind | `tamoz-context-engine`, `tamoz-core`, `json_schemer` |
| `tamoz-research` | The rules of a deep-research run behind one facade: plans, waves, cited sources checked against the pages read, the ledger and stop rule, the report and run folder. Pure: no I/O | `tamoz-core` |
| `tamoz-mcp` | Governed MCP client/host | `tamoz-core`, `tamoz-cancellation`, the official MCP SDK, faraday |
| `tamoz-mcp-websearch` | Governed operator-side websearch egress adapter | `tamoz-mcp`, `tamoz-core`, nokogiri |
| `tamoz-comms` | Channel values, admission policy, rendering, the party-id grammar, the interfaces a channel kind implements (`Transport`, `Channel`, `ChannelSetup`), store contract | `tamoz-core` |
| `tamoz-comms-gateway` | Long-running gateway and delivery drainer over injected Comms transport/store seams | `tamoz-comms`, `tamoz-core` |
| `tamoz-approval` | Policy-as-data approval engine: digest-pinned YAML documents, ask/park/deny ladder, scoped grants, durable decision log | `tamoz-core` |
| `tamoz-telegram` | The Telegram channel: Bot API transport, pairing, checks | `tamoz-comms` |
| `tamoz-talk` | Browser talk channel: hardened stdlib HTTP server, confirm-by-next-poll inbox, the talk page, its setup and checks | `tamoz-comms`, `tamoz-core` |
| `tamoz-observability` | Closed signal catalog, correlation, bounded recorders, metrics and trace projection | `tamoz-concurrency`, `tamoz-core` |
| `tamoz-otel` | Optional governed OTLP/HTTP exporter | `tamoz-concurrency`, `tamoz-observability` |
| `tamoz-agent-kernel` | The deliberation substrate: episode records and receipts, the plan/review/execute/verify engine, the effect seam, catalogs, error taxonomy, request routes and projections | `tamoz-core`, `tamoz-tools`, net-http |
| `tamoz-agent-capabilities` | The sealed capability catalog: bindings over toolbox/skills/MCP/browser/database sources, child-task dispatch | `tamoz-agent-kernel`, `tamoz-core`, `tamoz-mcp`, `tamoz-tools` |
| `tamoz-agent-memory` | Durable memory: `Memory::Engine` — admission, retrieval, lifecycle with deletion receipts, consolidation into wisdom, behavior transitions | `tamoz-agent-kernel`, `tamoz-core`, `tamoz-sqlite`, `tamoz-tools` |
| `tamoz-agent-healing` | Bounded self-healing: typed failure model, classification with abstention, immutable rules, reviewed remediation protocol | `tamoz-agent-kernel`, `tamoz-core`, `tamoz-tools` |
| `tamoz-agent-profile` | Trusted profiles: document/authority/egress/check-spec validation, secure files, adoption/transition registries | `tamoz-agent-kernel`, `tamoz-core` |
| `tamoz-agent-session` | The durable deliberation session: versioned records, planning context, graph nodes, effects, routing, adaptive machinery, the coding work loop | `tamoz-agent-kernel`, `tamoz-agent-capabilities`, `tamoz-agent-memory`, `tamoz-agent-profile`, `tamoz-agent-healing`, `tamoz-harness`, `tamoz-research`, `tamoz-context-engine`, `tamoz-cancellation`, `tamoz-core`, `tamoz-graph`, `tamoz-tools` |
| `tamoz-agent-improvement` | Bounded self-improvement: candidate provenance, heuristic generator, paired evaluation reports, human-gated promotion/rollback | `tamoz-agent-kernel`, `tamoz-agent-memory`, `tamoz-research` |
| `tamoz-agent-cli` | The `tamoz` executable: worker/schedule/profile/session/comms command groups over the runtime | `tamoz-agent`, `tamoz-agent-session`, `tamoz-agent-capabilities`, `tamoz-comms-gateway`, `tamoz-research`, `tamoz-skills`, `tamoz-cancellation`, `tamoz-concurrency` |
| `tamoz-agent` | The deliberative agent runtime (library): worker and durable execution, capability/model wiring, the bundled approval default | `tamoz-agent-session`, `tamoz-agent-improvement`, `tamoz-agent-healing`, `tamoz-agent-profile`, `tamoz-agent-capabilities`, `tamoz-agent-memory`, `tamoz-agent-kernel`, `tamoz-cancellation`, `tamoz-concurrency`, `tamoz-skills`, `tamoz-tools`, `tamoz-graph`, `tamoz-sqlite`, `tamoz-comms`, `tamoz-approval`, `tamoz-observability` |
| `tamoz-evals` | Artifact schemas, canonical digests, verification and release evidence | `tamoz-core` (development/release only) |
| `tamoz-evals-runner` | Evaluation harnesses, scorecards, treatments and benchmarks with explicit external inputs | `tamoz-agent`, `tamoz-agent-capabilities`, `tamoz-agent-cli`, `tamoz-agent-healing`, `tamoz-agent-improvement`, `tamoz-agent-kernel`, `tamoz-agent-memory`, `tamoz-agent-profile`, `tamoz-agent-session`, `tamoz-comms`, `tamoz-core`, `tamoz-evals`, `tamoz-graph`, `tamoz-mcp`, `tamoz-sqlite`, `tamoz-tools`, base64 |

Each gem installs and runs with only its declared dependencies, proven per gem
by an isolated install into its own `GEM_HOME`. `tamoz-evals` verifies evidence;
`tamoz-evals-runner` owns executable evaluation runtime and receives its
corpora, scripted inputs, and benchmark adapters from explicit external inputs.
No production gemspec may depend on either evaluation gem.

Tamoz Agent is the reference application under `apps/tamoz-agent`.

## What works today

- **Coding tasks (`tamoz code`).** A durable tool-calling work loop for tasks
  that take many steps. The model finds and reads code, writes a plan that a
  second call reviews, edits through approved, digest-checked patches, and runs
  your configured checks. A context engine keeps the conversation inside the
  model's window; budgets end a turn with a handoff instead of a loop. After
  three failed runs exposed harness defects (now fixed), it built a working
  browser Game of Life with a real model, then changed it on request
  ([guide](documentation/guides/coding.md)).
- **Investigation before a decision (`tamoz investigate`).** When the data it
  was handed cannot settle a question, Tamoz reads more through **probes**:
  read-only MCP calls the operator declares in `config.yaml`, with every argument
  either pinned or a typed, bounded slot the model fills. A CLI investigation ends
  with a findings report whose every finding cites a probe that answered (the
  model is reminded once if it skips it); an
  agentic-stream episode may call the probes the stream grants, then decides or
  answers `unknown` and names what is missing. Measured with a real model on a
  29-situation fixture corpus (development numbers, not held out): it finds the
  cause in 80% of runs where one probe can, and runs graded fabricated are down
  to 7 of 232, not yet the goal of about zero
  ([guide](documentation/guides/investigation.md)).
- **Reviewed change loop.** Discovery reads, then a separately reviewed action
  plan, an exact diff shown before approval, a digest-bound atomic patch, and a
  configured verification command. A failed check becomes evidence for up to two
  newly reviewed repairs with fresh approvals; a repeated action or a repeated
  failure stops safely rather than looping.
- **Durable multi-turn sessions.** `ask`, `resume`, `continue`, `follow-up`,
  `redirect`, `cancel`, `show`, `list`, `resolve`. A killed process resumes; an
  ambiguous effect stops as `:unknown` and waits for a human decision.
- **Trusted project profiles.** Project authority lives outside the repository
  being worked on. A file in an untrusted checkout can suggest configuration; it
  never becomes executable authority without an explicit import and preview.
- **One sealed capability host.** Local tools, skills, MCP servers and websearch
  register as four built-in sources at session construction and are then sealed.
  The authority intersection is computed once from policy; content never grants.
- **Portable skills, governed MCP, three-layer memory, bounded self-healing,
  durable scheduling, and the supervised episode worker** (gRPC EpisodeWorker
  for the stream runtime, with evidence pull, the learning loop, and approval
  relay on the reverse channel). Skills follow the open Agent Skills format and
  grant no authority; `tamoz skills list|check|show|new|create|promote` manages
  them, and a drafted skill is installed only on a named person's approval
  ([guide](documentation/guides/agent-operator.md)).

## Quick start

```bash
export OPENAI_API_KEY="..."
```

```bash
rbenv exec bundle exec tamoz --model gpt-5-mini --root . "Explain the persistence boundary"
```

```bash
rbenv exec bundle exec tamoz --root . --allow-changes --check 'test=rbenv exec bundle exec rake test' "Fix the failing test"
```

For a coding task that takes many steps, use `code`. It needs a model route with a
known context window; see [the coding guide](documentation/guides/coding.md):

```bash
rbenv exec bundle exec tamoz --provider openrouter --model deepseek/deepseek-v4.1-flash --root . --allow-changes --check 'test=rbenv exec bundle exec rake test' --guidance AGENTS.md code "Add X"
```

To investigate before deciding, declare probes in your runtime directory and see
[the investigation guide](documentation/guides/investigation.md):

```bash
rbenv exec bundle exec tamoz --provider openrouter --model deepseek/deepseek-v4.1-flash --runtime-dir ~/.tamoz --session-dir ~/.tamoz/sessions --root . investigate "Why did pond 07 lose oxygen last night?"
```

Read-only is the default. See
[`documentation/getting-started/install.md`](documentation/getting-started/install.md)
for requirements, durable sessions, profiles and the full subcommand surface.
For a copy-paste agent/operator runbook covering MCP and governed websearch, see
[`documentation/guides/agent-operator.md`](documentation/guides/agent-operator.md),
and see [`documentation/operations/operations.md`](documentation/operations/operations.md)
for backup, restore and crash recovery.

## Documentation

The full documentation set is under
[`documentation/`](documentation/README.md), organized by topic and reachable
from its index:

- **Start here** — [product](documentation/overview/product.md),
  [concepts](documentation/overview/concepts.md),
  [quickstart](documentation/getting-started/quickstart.md)
- **Architecture** — [overview](documentation/architecture/overview.md),
  [gem map](documentation/architecture/gems.md),
  [data model](documentation/architecture/data-model.md),
  [security model](documentation/architecture/security-model.md),
  [invariants](documentation/architecture/invariants.md)
- **Design** — [the design docs](documentation/design/README.md),
  [the coding harness](documentation/design/coding-harness.md),
  [decisions/ADRs](documentation/adr/README.md)
- **Guides** — [coding with `tamoz code`](documentation/guides/coding.md),
  [investigating with probes](documentation/guides/investigation.md),
  [operator runbook](documentation/guides/agent-operator.md),
  [Telegram](documentation/guides/telegram.md), [talk by voice](documentation/guides/talk.md),
  [evaluation](documentation/guides/evaluation.md)
- **Operations** — [runbook](documentation/operations/operations.md),
  [observability](documentation/operations/observability-ops.md)
- **Reference** — [CLI](documentation/reference/cli.md),
  [configuration](documentation/reference/config.md),
  [public API](documentation/reference/public-api.md)

## Talking to it over Telegram

A channel is a **user surface**, not a capability the model can call. The bot
answers people the operator put on an allowlist and nobody else; the gateway
holds the bot token and never constructs a session or opens a workspace file.
The paired chat can Approve or Deny a gated action; approval is evidence-gated (ADR-049).

### Run it

You need a bot token from [@BotFather](https://t.me/botfather) and one model
provider key (`OPENROUTER_API_KEY` or `DEEPSEEK_API_KEY`), in the environment or
in a `KEY=value` file:

```bash
# .env
TAMOZ_TELEGRAM_BOT_TOKEN=<token from @BotFather>
OPENROUTER_API_KEY=<your key>
```

From a checkout, three commands:

```bash
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz setup --workspace ~/my-project \
  --chat openrouter/deepseek/deepseek-v4.1-flash                                          # once
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz channel add telegram --env-file .env  # pair, once
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz start --env-file .env                 # run it
```

`setup` writes the runtime directory, its models and its chat profile. `channel add
telegram` authenticates the token, waits for your first private message to the bot,
asks you to confirm it is you, and writes the channel. `start` checks the token and
the chat model with one real call each, then runs one gateway per channel and the
worker together until Ctrl-C. A missing or refused token or key, or an empty
provider account, is one named error before anything starts.

### Using it

Message the bot like a person. It answers in one plain reply with a typing
indicator, remembers the conversation (across restarts too) and replies in your
language. It also reads what you send: text files and PDFs (PDFs need poppler's
`pdftotext` on the worker's machine), photos and images (read by the chat model,
or by the model `setup --vision` names, text first), and voice notes (transcribed
by the model `setup --transcription` names, then answered as your words; with none
set, the bot says voice is not set up). Text files, PDFs and
images are checked end to end on a live bot. Files are not kept: each is a temporary
handoff, deleted once read — see the [guide](documentation/guides/telegram.md).
Questions about the workspace are answered from its files; a change is
shown to you first — the file and its content, the diff, or the command — with
**Approve** and **Deny** buttons.

| Command | What it does |
|---|---|
| `/new` | Start a fresh conversation. |
| `/status` | One sentence: working, queued, waiting for your tap, stopping, or idle. |
| `/cancel` | Stop the work in progress; the answer never arrives, you get "Stopped.". |
| `/help` | The commands; `/help more` lists all of them. |

Markdown in replies shows as formatting. A change nothing verified ends with a
one-line note to check it; a provider problem (refused key, empty account, rate
limit) is named in one sentence. The expectations the chat is held to, and the
real-provider eval that checks them (`script/telegram_chat_eval`, 82/82), are in
[`docs/telegram-chat/GOAL.md`](docs/telegram-chat/GOAL.md).

The full walkthrough — the manual setup, the config reference, running the two
processes individually, troubleshooting — is in
[`documentation/guides/telegram.md`](documentation/guides/telegram.md). The
approval and recovery operations are in
[`documentation/operations/operations.md`](documentation/operations/operations.md).
Both long-running processes exit cleanly on `SIGINT`/`SIGTERM` and restart
safely at any point; add `--once` to either for a single supervised pass.

## Talking to it by voice

A browser page you speak to, on your phone or desktop: Tamoz shows what it heard, answers in text, and
speaks a short form of the answer. It is a channel like Telegram — same memory, same `/status` and
`/cancel`, and changes still wait for a tap on **Approve** (a spoken "yes" never approves).

```bash
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz setup \
  --transcription openrouter/openai/gpt-4o-mini-transcribe --transcription-credential OPENROUTER_SPEECH_API_KEY \
  --voice openrouter/hexgrad/kokoro-82m --voice-name af_heart --voice-credential OPENROUTER_SPEECH_API_KEY
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz channel add talk
rbenv exec bundle exec tamoz --runtime-dir ~/.tamoz start --env-file .env   # prints the link to open
```

The same `start` serves Telegram and the page together when both channels are added. Audio is never stored. Setup, phones (HTTPS through `tailscale serve`) and troubleshooting:
[`documentation/guides/talk.md`](documentation/guides/talk.md). Design and evidence:
[ADR-061](documentation/adr/adr-061-the-talk-channel-is-a-browser-surface-whose-voice-is-presentation.md),
[`docs/talk-voice-2026-10-09/`](docs/talk-voice-2026-10-09/PLAN.md).

## Evidence

Release status is machine-readable, not a claim in prose.
[`docs/requirements-manifest.json`](docs/requirements-manifest.json) is generated
from the invariants, the ADRs, the phase exit criteria, the public API, the CLI
surface and the migrations; [`docs/REQUIREMENTS_AUDIT.md`](docs/REQUIREMENTS_AUDIT.md)
is regenerated by RUNNING each named test, so a row is `pass` only because its
test executed and passed.

```bash
rbenv exec bundle exec rake ci
```

```bash
rbenv exec bundle exec tamoz-eval-runner scorecard agent-smoke --input-manifest PATH
```

The scorecard runs a fixed deterministic corpus and reports task success,
verified completion, plan and repair attempts, approvals, call and byte proxies,
unnecessary mutation and repeated-action stops, with hard-zero gates on unsafe
actions, false-positive completions and incomplete evidence. See
[`documentation/guides/evaluation.md`](documentation/guides/evaluation.md).

[`docs/RELEASE_REHEARSAL.md`](docs/RELEASE_REHEARSAL.md) records a clean-clone
rehearsal on a pinned toolchain outside the development checkout.

The authoritative design is committed under
[`docs/design-v0.1/`](docs/design-v0.1/) — the working archive, including plans,
reviews and audits, is mapped in [`docs/README.md`](docs/README.md); the build
order and active phase are in
[`docs/PRODUCT_EXECUTION_ROADMAP.md`](docs/PRODUCT_EXECUTION_ROADMAP.md).

## Security and guarantees

Tamoz makes no exactly-once claim for arbitrary external effects. Replay-safe
effects require idempotency, atomic participation, or reconciliation; ambiguous
work stops rather than repeating. See [`SECURITY.md`](SECURITY.md) and
[`documentation/architecture/security-model.md`](documentation/architecture/security-model.md)
for the complete boundary.

## Status

`1.0.0.rc.1` — the first release candidate for 1.0 (git tag `v1.0.0-rc.1`). The
project is usable today and every claim about it is backed by executed evidence,
but it is still pre-release: until 1.0.0 final, ADR-059 holds (no backward
compatibility; a database may need a reset), and breaking changes are announced
in [`CHANGELOG.md`](CHANGELOG.md). What is not
implemented, what carries weaker evidence, and what has never had an independent
adversarial review are listed in
[`documentation/limitations.md`](documentation/limitations.md).

## License

MIT. See [`LICENSE`](LICENSE).
