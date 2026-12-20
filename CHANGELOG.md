# Changelog

All notable changes to Tamoz are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and
this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html)
from its public release line onward.

## [Unreleased]

### Added

- What Tamoz Agent Studio asked of the runtime (decided with the owner on 2026-12-07; plan in
  `docs/STUDIO_REQUESTS_PLAN.md`): `queue add --request-id` (the same id again is one request), `queue changes` (every
  request status change after a cursor), `queue cancel`, `result` (one request's state, end reason, answer, report or
  declared result, usage and digest), `backup` (with `--timeout`), `status --json` with `drained`, and a
  `worker.heartbeat` line for every idle poll pass. Every `--json` document of these commands and every worker event
  names its shape in `schema`, listed in `documentation/reference/machine-outputs.md`.
- A profile's `work:` section (`max_model_calls`, `max_tool_calls`, `max_seconds`, an optional pinned `skill`), inside
  the profile digest, and `harness.result`: one declared result kind that a read-only turn with probes may end with
  (the tool `return_<name>`, checked against a schema file inside the runtime directory; ADR-065).
- `TAMOZ_REQUEST_TIMEOUT_S`: the time limit, in whole seconds, of one model call for every route.

### Changed

- The `model_calls` budget now also counts the work route's `model.converse.*` steps; before, a work-route turn never
  met it.
- The cancel stamp moves from the comms request to the request itself, and the schema is 28 (`0028.sql` replaces
  `0027.sql`; no upgrade path, ADR-059): a database of schema 27 is refused. `tamoz_request_changes` is new.

## [1.0.0.rc.1] - 2026-12-07

The first release candidate for 1.0. All gems move from `0.1.0.alpha.1` to
`1.0.0.rc.1` together. It is still a pre-release: ADR-059 (no backward
compatibility before 1.0) stays in force until 1.0.0 final, so an install from
`0.1.0.alpha.1` starts with a fresh database. Everything in this section shipped since
`0.1.0.alpha.1`.

### Added

- Rule promotion, Tamoz's part (ADR-055): every DIAGNOSE decision carries the
  `diagnosis_code` Tamoz derived, and the episode worker serves a new
  `DraftPlaybookRule` RPC when started with `--draft-model-policy ROLE`
  (handshake feature `draft_playbook_rule`). A draft is a typed proposal — a
  restricted-CEL condition over named features that holds on every cited
  verified case — or a typed decline. It carries no mode or activation, and
  only a human approval in `agentic-stream` lets a rule run. Graded by the
  rule-proposal scorecard and `script/rule_proposal_eval` (real model); the
  first results are in `documentation/limitations.md`.
- `tamoz setup`, `tamoz channel add telegram|talk`, `tamoz start` and
  `tamoz service install|status|uninstall` (launchd): one runtime, one agent,
  channels as ways in (ADR-062). Models come from `--provider/--model` or the
  runtime config.
- Telegram attachments: text files, PDFs (needs poppler's `pdftotext`), photos
  (read by the `--vision` model, else the chat model) and voice or audio notes
  (the `--transcription` model). A received file is a temporary handoff, deleted
  once the turn has read it; only what was read stays.
- The talk channel (`tamoz-talk`, ADR-061): talk to Tamoz from a browser page by
  voice or text, with a phone guide through Tailscale.

- Read-only self-diagnosis (ADR-060): `tamoz diagnose` (findings from rules
  kept as data in `gems/tamoz-observability/diagnosis/rules.yaml`), `tamoz
  explain` (one turn's decision record), `tamoz postmortem` (Markdown + JSON,
  optionally embedding a `tamoz investigate` findings report), and `tamoz
  mcp` (Tamoz's read-only stdio MCP server, whose `observe_*` tools let
  investigation probes read the same evidence). An unreadable database or
  journal health file is skipped and marks the report degraded. Built on `Tamoz::SQLite::RecordReader`, the read-only
  implementation of `TelemetryReader` (contract v2; v1 removed). Regulatory
  evidence (sealed audit trail, retention, reporting clocks) is designed in
  `docs/observability-self-diagnosis-2026-10-04/FUTURE_PLAN.md`, not built.

- `tamoz telegram setup|start`: pair a Telegram bot and run it from two
  commands. `setup` authenticates the token, pairs the first private sender the
  operator confirms, and writes the channel and workspace profile; `start`
  verifies the token and picks the first provider that answers, then runs the
  gateway and worker together. Chat turns run on the tool-calling work loop.
- `tamoz code`: the coding harness. A durable tool-calling work loop in
  `tamoz-agent-session`, with two new gems: `tamoz-context-engine` (frozen
  request header, append-only surface, spill, pruner, compaction, token meter,
  trace) and `tamoz-harness` (prompt pack, persona, project guidance via
  `--guidance`, living plan, loop budgets, finish contract). Context windows are
  recorded per route in `gems/tamoz-agent-kernel/data/model_windows.yml`, and
  worker/chat serve work turns with `--work-routing`.

- `tamoz-approval`: approval policy as digest-pinned YAML data (`policy/base.yaml`
  plus `implement`/`plan`/`review`/`auto`/`unattended` profiles) with a deny-first
  engine, scoped expiring grants, a durable decision log, and mid-session mode
  switches that survive restarts.

### Changed

- `tamoz setup`, `channel add` and `start` replace `tamoz init`,
  `tamoz telegram setup|start` and `tamoz talk setup|start`; the Fixed entries below
  that name the old commands describe behavior the new ones keep.
- Every channel's code lives in its adapter gem (`tamoz-telegram`,
  `tamoz-talk`); party ids follow one grammar for every channel.
- One approval engine everywhere: durable sessions and the one-shot runtime ask
  the same policy owner; a denial is a structured result the turn continues from.
- Approval prompts carry the evidence level from the journaled engine Decision;
  the hardcoded comms constant policy is gone.

### Fixed

- A model call the provider refuses with 429 or 503 is retried within the
  episode's `max_provider_retries` budget (none when unset), pausing for
  `Retry-After` (at most 30 s) or 2 s then 6 s. Replay reproduces the retries
  from the journal.
- A failed model or tool call in an episode names its cause (error class, code,
  HTTP status — never the provider body) instead of `graph_step_failed`, and the
  worker log says why an episode ended without a decision.
- The episode frame renders the exact diagnosis-document shape, so a real model
  no longer invents its own keys.
- The MCP server restarts when the SDK's read timeout wins the deadline race.
- A model reply containing a non-ASCII character no longer crashes a turn:
  `Tamoz::Core::JCS` now returns UTF-8 strings from a binary HTTP body.
- Interactive approval previews print once, not twice. A failed session names
  the error class next to the node.
- A long work turn ends on its loop budget with a handoff, instead of on the
  graph's 200-step limit.
- A reply cut off at the token limit continues the turn instead of failing it.
- `tamoz telegram setup` repairs a runtime directory that already has a channel
  but no `profiles/` directory (it adopts the unpinned channel and writes the
  profile) instead of dying with a raw backtrace; a missing or refused token and
  a missing, refused or out-of-credit key are each one named line.
- The gateway and worker can open a fresh runtime database at the same time
  without one dying on the migration lock.
- Approving from the paired Telegram chat now resumes the paused turn. A channel
  decision records a decision but no queued resume request, so a parked thread
  used to leave the worker's work list for good: the press was accepted and
  nothing happened. The worker re-admits a parked thread while a decision is
  waiting for it, and the resumed turn delivers its outcome to the chat.
- `/cancel` in Telegram stops the turn in progress. It used to queue behind the
  running turn, so the full answer arrived and only then "Stopped.". The worker
  now watches for the chat's cancel while a turn runs: an in-flight model call is
  abandoned, no further tool runs, and the chat gets "Stopped." instead of the
  answer. A bare `/cancel` stops everything open in the conversation.
- Telegram replies render Markdown (`code`, **bold**, code blocks, links) as
  formatting instead of raw symbols; the transport sends escaped HTML that
  always parses.
- A Telegram approval prompt shows what will change (the file and its content,
  the diff, or the command) instead of "I want to create a file". Its buttons are
  cleared once answered, the tap shows a toast, and a late tap on an old prompt
  says it is no longer waiting.
- A Telegram conversation no longer takes the bot down after a few long replies.
  History was trimmed to 500 characters but checked at 500 bytes, so a reply
  with Arabic, emoji or a dash crashed the gateway on the next message (and
  again after every restart). History is now clipped to the byte bounds, a
  message that still cannot be admitted gets a plain refusal instead of stopping
  the gateway, a long multi-byte answer is delivered (parts were checked at 4096
  bytes, not characters), and a reply the channel cannot carry ends with the
  failure line instead of silence.
- Re-running `tamoz telegram setup` (or editing the channel's profile) no longer
  breaks the conversations bound to the old profile: every message used to fail
  on the stale authority pin. The conversation moves to a fresh thread bound to
  the current profile and the bot says so once.
- An unreachable MCP server no longer fails every session: its tools are left
  out and the worker log says which server could not be started.
- `tamoz telegram start` refuses to start a second bot on the same token and
  names the running pid, waits out a crashed run's hold on Telegram, and names
  the key variable a refused provider was tried with.
- `TAMOZ_TELEGRAM_API_ORIGIN` points the Telegram client at a self-hosted Bot
  API server (or the eval's stand-in).
- `tamoz telegram setup` accepts `--env-file` like `start`, so both commands
  read the bot token from the same file.
- `/status` answers in one plain sentence (working, queued, waiting for your
  approval, stopping, or nothing running); `--diagnostic` keeps the detail.

### Removed

- The schema 1 runtime config and `tamoz config migrate`: only schema 2 loads,
  and an older directory is refused with a pointer to `tamoz setup` (ADR-059).
- Reading a model from `TAMOZ_PROVIDER`, `TAMOZ_MODEL` or `TAMOZ_<ROLE>_*`.
- `ApprovalDeniedError`, the tools-gem approval plumbing, and every
  approve-all bypass flag; unattended behavior is a policy profile, not a flag.

## [0.1.0.alpha.1] - 2026-08-13

### Added

- Initial public documentation set under `documentation/`: overview, architecture,
  design, the ADR index, guides, operations, reference, and limitations.
- Governance files: `CODE_OF_CONDUCT.md`, `SUPPORT.md`, and this changelog.
- The 13-gem monorepo layout: `tamoz-core`, `tamoz-graph`, `tamoz-sqlite`,
  `tamoz-tools`, `tamoz-agent`, `tamoz-evals`, `tamoz-mcp`, `tamoz-scheduler`,
  `tamoz-stream`, `tamoz-comms`, `tamoz-telegram`, `tamoz-observability`, and
  `tamoz-otel`.
- The reviewed change loop: plan, review, approval, verified effect, bounded repair.
- Durable sessions that resume from their last committed barrier after a crash.
- Trusted profiles that pin project authority outside the repository.
- The sealed capability host with four closed-world built-in sources.
- Three-layer memory (experience, knowledge, wisdom) with deletion and provenance safety.
- Bounded self-healing on a durable circuit (DR-2).
- Durable scheduling (`at` and `interval`) in `tamoz-scheduler`.
- The supervised episode worker with gRPC contracts in `tamoz-stream`.
- Telegram as an operator channel with evidence-gated approval (ADR-049).

> Pre-release. The public contract is still evolving; see
> [documentation/limitations.md](documentation/limitations.md).
