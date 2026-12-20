# Compatibility matrix

This page states what Tamoz supports today and what it deliberately does not. The matrix is version-pinned: every row is true for `1.0.0.rc.1` (pre-release) and is checked by CI and by the release audit. Honesty markers are a deliberate pattern — see [../limitations.md](../limitations.md) for the full counterpart list.

Current version: `1.0.0.rc.1` (pre-release).

## What is supported

| Surface | Support | Details |
|---|---|---|
| Ruby | `>= 3.3, < 5.0` | The gemspecs and the `Gemfile` declare the range. The repository pins `3.3.11` in `.ruby-version`, and CI runs that one version on Ubuntu |
| SQLite | via the `sqlite3` gem `~> 2.9` | Single-file database, no server to run; WAL enabled, one fenced writer |
| Model providers | nine OpenAI-compatible providers; two native-protocol providers are rejected | Model access uses the kernel transport; Anthropic and Gemini require an explicit OpenRouter selection |
| Locales | UTF-8 or `LC_ALL=C` | Local `rake ci_full` runs use both; CI sets no locale |
| Platforms | macOS and Linux | Development toolchain; CI runs on Ubuntu only; no Docker image yet (see below) |
| MCP | official Ruby SDK (`mcp` `~> 1.1`) | Governed client/host: immutable server admission, pinned catalogs, invocation supervision |
| gRPC | `grpc` `~> 1.83`, `google-protobuf` `~> 4.35` | The supervised EpisodeWorker for the stream runtime |
| Telegram | Telegram Bot API, stdlib-only HTTP | `tamoz-telegram` implements the `Tamoz::Comms::Transport` seam |
| JSON | canonical digesting | RFC-8785 canonical JSON serialization (JCS) with a stored digest epoch |
| Database migrations | One checksummed migration builds the schema; no upgrade path | Schema `CURRENT_VERSION = 28`; ordinals are never reused, and a database at another version is refused |

### Gems and their runtime dependencies

All thirty-two gems are at `1.0.0.rc.1`, MIT-licensed, and declare `required_ruby_version >= 3.3 < 5.0`. Each installs and runs with only its declared dependencies, proven per gem by an isolated install into its own `GEM_HOME`.

| Gem | Depends on |
|---|---|
| `tamoz-core` | stdlib, `zeitwerk ~> 2.6` |
| `tamoz-cancellation` | `tamoz-core` |
| `tamoz-concurrency` | `tamoz-cancellation`, `tamoz-core` |
| `tamoz-graph` | `tamoz-cancellation`, `tamoz-concurrency`, `tamoz-core`, `zeitwerk ~> 2.6` |
| `tamoz-scheduler` | `tamoz-core` |
| `tamoz-stream` | `tamoz-cancellation`, `tamoz-core`, `grpc ~> 1.83`, `google-protobuf ~> 4.35` |
| `tamoz-sqlite` | `tamoz-approval`, `tamoz-graph`, `tamoz-scheduler`, `tamoz-stream`, `sqlite3 ~> 2.9` |
| `tamoz-skills` | `tamoz-core` |
| `tamoz-tools` | `tamoz-cancellation`, `tamoz-core`, `tamoz-skills` |
| `tamoz-context-engine` | `tamoz-core` |
| `tamoz-harness` | `tamoz-context-engine`, `tamoz-core`, `json_schemer ~> 2.4` |
| `tamoz-research` | `tamoz-core` |
| `tamoz-mcp` | `tamoz-cancellation`, `tamoz-core`, `mcp ~> 1.1`, `faraday ~> 2.0` |
| `tamoz-mcp-websearch` | `tamoz-core`, `tamoz-mcp`, `nokogiri ~> 1.18` |
| `tamoz-comms` | `tamoz-core` |
| `tamoz-comms-gateway` | `tamoz-comms`, `tamoz-core` |
| `tamoz-approval` | `tamoz-core` |
| `tamoz-telegram` | `tamoz-comms` |
| `tamoz-talk` | `tamoz-comms`, `tamoz-core` |
| `tamoz-observability` | `tamoz-concurrency`, `tamoz-core` |
| `tamoz-otel` | `tamoz-concurrency`, `tamoz-observability` |
| `tamoz-agent-kernel` | `tamoz-core`, `tamoz-tools`, `net-http ~> 0.5` |
| `tamoz-agent-capabilities` | `tamoz-agent-kernel`, `tamoz-core`, `tamoz-mcp`, `tamoz-tools` |
| `tamoz-agent-memory` | `tamoz-agent-kernel`, `tamoz-core`, `tamoz-sqlite`, `tamoz-tools` |
| `tamoz-agent-healing` | `tamoz-agent-kernel`, `tamoz-core`, `tamoz-tools` |
| `tamoz-agent-profile` | `tamoz-agent-kernel`, `tamoz-core` |
| `tamoz-agent-session` | `tamoz-agent-capabilities`, `tamoz-agent-healing`, `tamoz-agent-kernel`, `tamoz-agent-memory`, `tamoz-agent-profile`, `tamoz-cancellation`, `tamoz-context-engine`, `tamoz-core`, `tamoz-graph`, `tamoz-harness`, `tamoz-research`, `tamoz-tools` |
| `tamoz-agent-improvement` | `tamoz-agent-kernel`, `tamoz-agent-memory`, `tamoz-research` |
| `tamoz-agent-cli` | `tamoz-agent`, `tamoz-agent-capabilities`, `tamoz-agent-session`, `tamoz-cancellation`, `tamoz-comms-gateway`, `tamoz-concurrency`, `tamoz-research`, `tamoz-skills` |
| `tamoz-agent` | `tamoz-agent-capabilities`, `tamoz-agent-healing`, `tamoz-agent-improvement`, `tamoz-agent-kernel`, `tamoz-agent-memory`, `tamoz-agent-profile`, `tamoz-agent-session`, `tamoz-approval`, `tamoz-cancellation`, `tamoz-comms`, `tamoz-concurrency`, `tamoz-graph`, `tamoz-observability`, `tamoz-skills`, `tamoz-sqlite`, `tamoz-tools` |
| `tamoz-evals` | `tamoz-core` (development/release only); **no production gem may depend on it** (enforced by test) |
| `tamoz-evals-runner` | `tamoz-agent`, `tamoz-agent-capabilities`, `tamoz-agent-cli`, `tamoz-agent-healing`, `tamoz-agent-improvement`, `tamoz-agent-kernel`, `tamoz-agent-memory`, `tamoz-agent-profile`, `tamoz-agent-session`, `tamoz-comms`, `tamoz-core`, `tamoz-evals`, `tamoz-graph`, `tamoz-mcp`, `tamoz-sqlite`, `tamoz-tools`, `base64 ~> 0.2`; caller-owned evaluation inputs are supplied explicitly |

## Not yet supported

These are gaps, not claims. Where a gap is measured by the release audit, keep reading [../limitations.md](../limitations.md) — this list stays consistent with it.

- **No Windows guarantee.** CI runs on Ubuntu only; Windows has no documented support.
- **No Docker packaging.** The framework ships as gems and a CLI. There is no container image yet; supervision is done by whatever supervises a foreground process (launchd, systemd, runit).
- **No managed cloud.** Single operator, many sessions — no hosted multi-tenant platform, no auth server, no billing.
- **Cron and civil-time scheduling are partial (invariant 39).** `tamoz-scheduler` ships `at` (one-shot at a UTC instant) and `interval` (every N seconds). Cron expressions and IANA timezones are not implemented — "every weekday at 09:00 local time" cannot be expressed.
- **Skill installation and update are partial (invariant 43).** Skills compile from operator-configured directories into immutable, content-addressed snapshots; there is no install/update/self-improvement pipeline. You place skill trees on disk yourself, out of band.
- **No exactly-once for arbitrary external effects.** Replay-safe effects require idempotency, atomic participation, or reconciliation; ambiguous work stops as `:unknown`.
- **No real physical actuation.** The only effector is the simulator; connecting a real actuator requires an explicit owner decision and a separate safety review.
- **No streaming-input engine.** The P14 engine is retired; Tamoz runs one sealed, digest-verified Situation snapshot per episode. The continuous plane belongs to the stream runtime.
- **Observability is partial.** The closed signal catalog, journal, and metrics/trace projection ship; the authoritative SQLite read-only telemetry adapter and durable model-usage persistence do not yet.

## Versioning policy

All gems share `1.0.0.rc.1` and move together. A release candidate is still pre-1.0: until 1.0.0 final, [ADR-059](../adr/adr-059-no-backward-compatibility-before-1-0.md) holds, so an upgrade may require a fresh database. Compatibility semantics are defined by the 61-clause invariant contract ([invariants.md](../architecture/invariants.md)), whose clauses may change only through an ADR with a migration and new conformance tests. The public API may move before 1.0.

## Next reads

- [../getting-started/install.md](../getting-started/install.md) — requirements and installation
- [../limitations.md](../limitations.md) — the measured counterpart to this matrix
- [../architecture/gems.md](../architecture/gems.md) — the gem map in depth
- [../architecture/invariants.md](../architecture/invariants.md) — the executable contract behind the matrix
