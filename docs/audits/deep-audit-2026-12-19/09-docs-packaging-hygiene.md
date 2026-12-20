# Documentation, decision records, packaging and repo hygiene — deep audit, 2026-12-19

Auditor 9 of 9. Scope: the two doc trees (`docs/` and `documentation/`), the decision records
(architecture decision records, "ADRs", in `documentation/adr/`), the 32 gemspecs, the Gemfile,
what is committed, the scripts, the open-source front door files, and the changelog.

Nothing in the repo was changed except this file.

## What I read and ran

Read: `AGENTS.md`, `README.md`, `CONTRIBUTING.md`, `SECURITY.md`, `SUPPORT.md`, `CODE_OF_CONDUCT.md`,
`LICENSE`, `CHANGELOG.md`, `docs/README.md`, `.gitignore`, `.github/workflows/ci.yml`, `Gemfile`,
`Gemfile.lock`, `gems/gemspec_helper.rb`, all 32 `gems/*/*.gemspec`, the `Rakefile` task list,
`script/adr_validate.rb`, the headers of all 65 decision records, the first lines of every top-level
file in `docs/`, `docs/RELEASE_1_0_0_RC_1_BAR.md`, `docs/PRODUCT_EXECUTION_ROADMAP.md`,
`documentation/roadmap.md`, `documentation/architecture/invariants.md`, `docs/design-v0.1/README.md`,
`gems/tamoz-agent-cli/lib/tamoz/agent/cli.rb` (the verb table), `gems/tamoz-agent-cli/lib/tamoz/agent/channel_kinds.rb`,
`gems/tamoz-agent-kernel/data/model_windows.yml`.

Ran (all read-only):

| Command | Result |
|---|---|
| `ruby script/adr_validate.rb` | passed: "65 ADRs, next number 66" |
| `ruby script/adr_verify.rb` | passed: "618 evidence citations all hold" |
| `ruby -Itest test/documentation_tree_test.rb` (what `rake docs:check` runs) | 7 runs, 4477 assertions, 0 failures |
| `git ls-files` counts and sizes | 2653 tracked files; `docs/` 660, `documentation/` 195, `script/` 57, `scripts/` 1 |
| A throwaway script that checks every Markdown link and every back-ticked repo path in 157 doc files (root files, `documentation/**` except decision records and evidence, every gem README, `.agent/rules/*`) | 0 dead Markdown links, 36 dead back-ticked paths |
| A throwaway script that compares each gem's `require` lines and `Tamoz::<Gem>` constant use with its gemspec | results in finding 6 |
| A throwaway script that compares the three gem tables in the docs with the gemspecs | results in finding 5 |
| `grep` of every `script/*` name across Rakefile, CI, `documentation/`, `gems/`, `test/`, `bin/`, `.agent/` | results in finding 9 |
| A throwaway script that checks every back-ticked class name (`Tamoz::…`) in 79 doc files against the `class`/`module` lines in `gems/*/lib` | 0 real misses |
| `grep` for the worker's network-port gap in `SECURITY.md`, `documentation/limitations.md`, `documentation/architecture/security-model.md` | nothing found; see finding 15 |
| `git log v1.0.0-rc.1..origin/main` | 3 commits after the tag, one is a feature |
| `gh release list` | one release: "Tamoz 1.0.0.rc.1", pre-release, tag `v1.0.0-rc.1`, 2026-12-07 |

The throwaway scripts are in `/private/tmp/claude-501/s/161096647215/scratchpad/` (`links.rb`, `deps.rb`,
`consts.rb`, `gemmap.rb`). They are small and can be rerun.

## Summary table

| # | Finding | Severity | Confidence | Effort |
|---|---|---|---|---|
| 1 | The contributor guide and the agent guide both describe the CI wrongly, in opposite directions | High | confirmed by reading (`ci.yml`) | S |
| 2 | CI skips every change that touches only `docs/`, `documentation/` or a `.md` file, so the decision-record checks and committed evidence are never checked there | High | confirmed by reading | S |
| 3 | The changelog has no entry for the feature merged after the release tag, and the code after the tag still says `1.0.0.rc.1` | High | confirmed by running `git log` | S |
| 4 | The quickstart's first real-model command uses a model name the project's own catalog says is no longer served | High | confirmed by reading (no real call made) | S |
| 5 | The gem map exists in three hand-kept copies that disagree with the gemspecs and with each other | Medium | confirmed by running a script | S |
| 6 | Packaging: the command-line gem uses nine other gems it does not declare; four gems require `net/http` without declaring it; every gem's "documentation" link points at the internal archive | Medium | confirmed by running a script | S |
| 7 | "Authoritative" text lives in a folder that calls itself a "historical archive"; three files disagree about where the rules live | Medium | confirmed by reading | S |
| 8 | Plan sprawl: 70 top-level plan files in `docs/`, about 25 still say "active", "proposed" or "accepted for implementation" months after the work shipped or was dropped | Medium | confirmed by reading first lines and git dates | M |
| 9 | Five scripts have no caller outside the archive; `scripts/` holds one file beside `script/` with 56 | Low | confirmed by running grep | S |
| 10 | 36 dead paths in published docs; 32 of them sit in three old investigation and study folders that were moved into `documentation/` | Medium | confirmed by running a script | S |
| 11 | 14 of 54 accepted decision records are marked "Partial"; one record the changelog ships as a feature is still "Proposed" | Medium | confirmed by running grep | M |
| 12 | The command-line reference omits 10 of the 41 commands the code accepts | Low | confirmed by running grep | S |
| 13 | Small front-door gaps: no named contact in the conduct file; changelog lists a command as "Added" that the same release replaced | Low | confirmed by reading | S |
| 14 | Local clutter that is ignored by git but costs 1.5 GB of disk | Low | confirmed by running `du` | S |
| 15 | A known security gap (the worker's network port has no authentication and listens on all interfaces) is written only in a decision record; the security policy, the limitations page and the security model do not mention it | High | confirmed by reading and grep | S |
| 16 | The README's "Evidence" section links to a release rehearsal from 2026-08-06 and a manifest pinned to `0.1.0.alpha.1` (the manifest part is known and deferred in the release bar) | Medium | confirmed by reading | S |

Rows are in the order I found them, not by severity. The High rows are 1, 2, 3, 4 and 15.

## Findings

### 1. The contributor guide and the agent guide both describe the CI wrongly

**What is wrong.** Two files tell people what CI checks. Both are wrong, in opposite directions.

**Evidence.**

- `AGENTS.md:19` says: "CI runs neither enola nor RuboCop, so only your local run checks them."
  `.github/workflows/ci.yml:38` runs `bundle exec rubocop` on the whole repo before `rake ci`.
  The enola half is true in effect: `Rakefile:457-463` skips the architecture check when the enola
  binary is absent, and the CI image does not install it.
- `CONTRIBUTING.md:67` says every pull request must pass "CI on Ruby 3.3, 3.4, and 4.0."
  `.github/workflows/ci.yml:36` runs one Ruby only: `ruby-version: ".ruby-version"` (3.3.11). There is
  no matrix. The comment at `ci.yml:33-35` explains why a floating version is not allowed.
- `documentation/getting-started/install.md:24` says of the locale: "either a UTF-8 locale or
  `LC_ALL=C` — both are gated in CI". `ci.yml` is 39 lines, has one job, and sets no locale
  (`grep -n "LANG\|LC_ALL" .github/workflows/ci.yml` returns nothing). Only one locale runs, whichever
  the runner has. `AGENTS.md` asks for `ci_full` under both locales, but that is a local habit, not CI.
- `documentation/getting-started/install.md:26-27` says "any Ruby `>= 3.3, < 5.0` with Bundler works".
  Nothing tests that.
- `CONTRIBUTING.md:64` says every pull request must pass `rake docs:check`. CI does not run that task
  by name. This one is fine in effect: the test behind it, `test/documentation_tree_test.rb`, is not in
  the Rakefile's slow or serial lists (`grep documentation_tree_test Rakefile` shows only line 583), so
  it runs in the fast set inside `rake ci`. But see finding 2: doc-only changes skip CI entirely.
- `CONTRIBUTING.md:65-66` says every pull request must pass "the Enola architecture check". CI
  skips it (see above).

- The project's own retired decision record on Ruby versions agrees with CI, not with the guide:
  `documentation/adr/retired/adr-010-ruby-3-3-floor-3-4-and-4-0-primary-targets.md:6-11` says it
  "named 3.4 and 4.0 as untested future targets" and "Retirement does not establish support for
  another Ruby version."

**Why it matters.** `gems/gemspec_helper.rb:21` declares `required_ruby_version >= 3.3, < 5.0`. The
contributor guide says Ruby 3.4 and 4.0 are tested. They are not, and a retired record says so in words. So the gems promise support for two
Ruby lines that nothing checks. That is a real risk for a release candidate. The wrong line in
`AGENTS.md` makes agents believe RuboCop offences can only be caught locally, when in fact CI will
fail the pull request.

**Recommended fix (simplest).** Fix the two sentences to match `ci.yml`. For Ruby versions, pick one:
either say "CI runs the Ruby pinned in `.ruby-version`" and narrow `required_ruby_version` to what is
tested, or keep the wide range and say plainly that 3.4 and 4.0 are untested. Do not add a matrix
unless the owner wants one (the sealed-build fingerprint comment says a second Ruby changes committed pins).

**How to prove the fix.** A small test that reads `ci.yml` and fails when `CONTRIBUTING.md` names a
Ruby version that `ci.yml` does not run. Today it would fail on "3.4" and "4.0".

### 2. CI skips doc-only changes, so decision records and committed evidence go unchecked

**What is wrong.** `.github/workflows/ci.yml:4-13` has `paths-ignore` for `**.md`, `docs/**` and
`documentation/**`, on both pull requests and pushes to main. A change that touches only those paths
runs no CI at all.

**Evidence.** These paths hold files that tests and gates read:

- `documentation/adr/*.md` and `documentation/adr/catalog.json` — checked by `adr:validate` and
  `adr:verify`, which are the first steps of `rake ci` (`Rakefile:546`).
- `documentation/benchmark/BENCHMARK_PROTOCOL.json` and the holdout pins — `AGENTS.md` says these
  "change only as a reviewed update" and `test/benchmark_protocol_test.rb` pins the file's hash.
- Machine evidence in `docs/` that tests read. Count of test files that name each
  (`grep -rl <name> test gems/*/test`): `public-api.json` 3, `requirements-audit.json` 2,
  `requirements-manifest.json` 1, `dependency-review.json` 1, `autonomy-scorecard.json` 1,
  `benchmark.json` 1, `release-evaluation-manifest.json` 1, `release-rehearsal.json` 1.
  (`code-quality-baseline.json` is read by 3 scripts and no test.) `AGENTS.md` calls these "second
  homes only `ci_full` catches".
- `docs/design-v0.1/**` — checked by `design:validate`, also in `rake ci`.

So a pull request that edits a decision record, a pinned benchmark file or a committed manifest, and
nothing else, is merged with no check. The owner rule "Keep the record true" depends on
`rake adr:validate adr:verify`, and CI is set up to skip exactly the changes that rule is about.

**Why it matters.** The repo's strongest doc gates (65 records, 618 checked citations, 4477 link
assertions) only run when code changes too. A doc-only change is where they matter most.

**Recommended fix (simplest).** Narrow the ignore list. Keep ignoring nothing, or at most ignore
`docs/**/*.md` only (plain plans). Do not ignore `documentation/**`, `docs/**/*.json` or
`docs/design-v0.1/**`. Two lines changed in one file.

**How to prove the fix.** Open a pull request that changes only one decision record's status line to
an invalid value. Today: no CI run. After the fix: `adr:validate` fails.

### 3. The changelog is missing the feature merged after the tag

**What is wrong.** `CHANGELOG.md:9` has an empty `## [Unreleased]` section. Three commits are on
`origin/main` after the tag `v1.0.0-rc.1`, and one is a feature.

**Evidence.**

```
$ git log --oneline v1.0.0-rc.1..origin/main
3f4e6000 Merge pull request #89 from ghassan-ai-projects/studio-runtime-requests
3480d039 test: lint work_loop_result_test (AbcSize, MultipleAssertions)
bad3be1e feat: Agent Studio runtime requests (TZ-1..TZ-12)
```

`git show --stat bad3be1e -- CHANGELOG.md` prints nothing: the commit did not touch the changelog.
The same commit adds two command-line verbs (`'result' => :cmd_result` and `'backup' => :cmd_backup`
in `gems/tamoz-agent-cli/lib/tamoz/agent/cli.rb`), a new file
`gems/tamoz-agent-cli/lib/tamoz/agent/cli_request_commands.rb` (198 lines), a new profile validator
`gems/tamoz-agent-profile/lib/tamoz/agent/profile/work_validator.rb`, a new decision record
(number 65, "a runtime may declare one schema-checked result"), and edits
`documentation/reference/cli.md`, `config.md` and `machine-outputs.md`. `grep -n "Studio\|ADR-065" CHANGELOG.md`
returns nothing.

Second point: all 30 `version.rb` files still say `1.0.0.rc.1` (`grep -rn "VERSION = " gems/*/lib`
gives 30 lines, one value; `tamoz-comms-gateway` and `tamoz-evals-runner` reuse another gem's file). So `main` now carries code that differs from the tag but reports the
same version. `SUPPORT.md` asks bug reporters for "the version you are on (for example `1.0.0.rc.1`)":
that answer no longer identifies one code state.

**Why it matters.** The changelog is the one file a user of a release candidate reads. A new verb, a
new profile field and a new record are user-visible.

**Recommended fix (simplest).** Add the entry under `[Unreleased]` now. Add one row to the quality-bar
template: "user-visible change → changelog entry in the same change". No version bump is needed until
the next tag, but say in `SUPPORT.md` to give the commit hash when running from a checkout.

**How to prove the fix.** A test that fails when `git log <last tag>..HEAD` has a `feat:` commit and
the `[Unreleased]` section is empty. It fails today.

### 4. The quickstart's first real-model command names a retired model

**What is wrong.** `documentation/getting-started/quickstart.md:45` tells a new user to run
`tamoz --provider deepseek --model deepseek-v4-flash --root . "..."`. The project's own model catalog
says that name is gone.

**Evidence.** `gems/tamoz-agent-kernel/data/model_windows.yml:41-47`, the entry for
`deepseek/deepseek-flash`, checked 2026-09-23: "The legacy names deepseek-chat, deepseek-v4-flash and
deepseek-v4-flash-vision-exp are no longer served by this endpoint." The catalog has no
`deepseek/deepseek-v4-flash` key at all (`grep '"deepseek/'` shows only `deepseek-flash` and
`deepseek-v4-pro`). The same dead name is in `documentation/getting-started/install.md:104` and
`documentation/guides/agent-operator.md:26` (`tamoz setup --chat deepseek/deepseek-v4-flash`).
`README.md:123` and `:130` use a different, current name (`openrouter` with `deepseek/deepseek-v4.1-flash`).
The reference page agrees with the catalog: `documentation/reference/model-providers.md:51-52` lists
only `deepseek/deepseek-flash` and `deepseek/deepseek-v4-pro` for the direct DeepSeek provider. (The
old name is still listed for the OpenRouter provider, line 54, so it is dead only on the direct one,
which is the one the quickstart uses.)

**Why it matters.** This is the first command a new user runs against a real model. I did not call a
real model, so I mark this "confirmed by reading": the catalog says the provider refuses the name.

**Recommended fix.** Replace the three lines with a name that is a key in `model_windows.yml`.

**How to prove the fix.** A test that pulls every `--provider X --model Y` and `--chat X/Y` pair out of
`README.md` and `documentation/**/*.md` and asserts `X/Y` is a key in `model_windows.yml`. It fails today
on three lines.

### 5. Three hand-kept gem maps that disagree with the gemspecs and each other

**What is wrong.** The table "gem → what it is → what it depends on" is written by hand in three
places: `README.md:20-51`, `documentation/getting-started/install.md:56-87` and
`documentation/architecture/gems.md:100-131`. All three list all 32 gems (good). All three get
dependencies wrong, in different rows.

**Evidence** (script output; Tamoz-to-Tamoz dependencies only, third-party omissions left out):

| Gem | Gemspec says | README.md | install.md | architecture/gems.md |
|---|---|---|---|---|
| `tamoz-stream` | needs `tamoz-cancellation` | omits (line 25) | ok | omits (line 105) |
| `tamoz-tools` | needs `tamoz-cancellation` | omits (line 28) | ok | ok |
| `tamoz-sqlite` | needs `tamoz-approval` | ok | omits (line 69) | omits (line 106) |
| `tamoz-observability` | needs `tamoz-concurrency` | omits (line 39) | ok | omits (line 117) |
| `tamoz-otel` | needs `tamoz-concurrency` | omits (line 40) | ok | omits (line 118) |
| `tamoz-agent-improvement` | needs `tamoz-research` | ok | omits (line 83) | ok |
| `tamoz-agent-cli` | needs `tamoz-skills`, `tamoz-research` | omits skills (line 48) | omits both (line 84) | omits skills (line 128) |
| `tamoz-agent` | needs `tamoz-skills` | ok | omits (line 85) | ok |

Third-party dependencies are also left out unevenly (for example `json_schemer` for `tamoz-harness` is
in the README but not in the other two; `sqlite3` is missing only in `architecture/gems.md:106`).

A guard exists but covers only half: `test/documentation_surface_test.rb:77`
(`test_the_install_guide_lists_every_packaged_gem`) checks the gem names in `install.md`, not the
dependency column, and not the other two files. `install.md:10-12` tells the reader "the gem list
must match what the repository actually packages", which reads as a stronger promise than the test keeps.

**Why it matters.** The README sells "each gem installs and runs with only its declared dependencies"
(`README.md:53`). The table next to that sentence is the declared list a reader sees, and it is wrong.

**Recommended fix (simplest).** Keep one table (in `documentation/architecture/gems.md`), link to it
from the other two, and add one test that compares its dependency column with the gemspecs. Less
text, one check. Do not generate the table: a comparison test is less machinery.

**How to prove the fix.** The comparison script (`gemmap.rb` in the scratchpad) prints 12 wrong rows
per file today; as a test it fails today.

### 6. Packaging: undeclared direct dependencies and a wrong documentation link

Overall the packaging is in good shape (see "What is good"). Three real gaps:

**6a. The command-line gem uses nine gems it does not declare.**
`gems/tamoz-agent-cli/tamoz-agent-cli.gemspec` declares 8 Tamoz gems. Its code names constants from
nine more:

| Used gem | Lines | First place |
|---|---|---|
| `tamoz-comms` | 16 | `gems/tamoz-agent-cli/lib/tamoz/agent/cli_comms_commands.rb:59` |
| `tamoz-observability` | 15 | `.../cli_self_observation_commands.rb:23` |
| `tamoz-sqlite` | 8 (and an explicit `require 'tamoz/sqlite'` at `cli_authority.rb:185`) | `.../cli_authority.rb:190` |
| `tamoz-approval` | 5 | `.../cli_interrupt_answers.rb:26` |
| `tamoz-harness` | 2 | `.../cli_argument_parser.rb:114` |
| `tamoz-tools` | 1 | `.../cli_improvement_commands.rb:24` |
| `tamoz-scheduler` | 1 | `.../cli_schedule_commands.rb:85` |
| `tamoz-graph` | 1 | `.../cli_turn_stream.rb:38` |
| the `mcp` gem (third party) | `require 'mcp'` | `.../mcp_server.rb:4` |

All of these arrive today through `tamoz-agent`'s own dependencies, so nothing breaks. But the gems
are meant to be published one by one, and the README's claim is "only its declared dependencies". If
`tamoz-agent` ever drops one (say `tamoz-observability`), the command-line gem breaks with no gemspec
change to warn anyone. The same pattern, smaller: `tamoz-agent` uses `tamoz-harness`
(`runtime_config_rules.rb:102`) and `tamoz-scheduler` (`worker.rb:181`) without declaring them;
`tamoz-sqlite` has `require 'tamoz/core'` (`artifact_store.rb:5`) without declaring `tamoz-core`.

Also the other way: `tamoz-agent-cli` declares `tamoz-concurrency` but no file under its `lib/` or
`exe/` mentions `Concurrency` (grep returns 0 files); `tamoz-evals-runner` declares `tamoz-mcp` and
`tamoz-agent-healing` and grep finds no `Mcp::` or `Healing` in its `lib/`. These three are suspected
unused (a constant could be reached under another name; I did not trace every call).

**6b. `net/http` is declared by one gem and silently used by four.**
`gems/tamoz-agent-kernel/tamoz-agent-kernel.gemspec` declares `net-http ~> 0.5`. Four other gems
`require 'net/http'` and do not: `gems/tamoz-mcp-websearch/lib/tamoz/mcp/websearch/egress_client.rb:3`,
`gems/tamoz-otel/lib/tamoz/otel/http_exporter.rb:5`, `gems/tamoz-stream/lib/tamoz/stream/sse_transport.rb:4`,
`gems/tamoz-telegram/lib/tamoz/telegram/client.rb:4`. It works because `net-http` ships with Ruby. The
problem is only that the rule is uneven: either all five declare it or none does.

**6c. Every gem's "documentation" link points at the internal archive.**
`gems/gemspec_helper.rb:52`: `"documentation_uri" => "#{REPOSITORY}/tree/main/docs"`. `docs/README.md:1-9`
says `docs/` is "the internal working archive, not the public documentation set" and that the public
docs are in `documentation/`. So the link on each gem's RubyGems page will send users to 100 plan
files. `changelog_uri` (`gemspec_helper.rb:51`) points at `/releases`, not at `CHANGELOG.md`. That is fine
today: `gh release list` shows "Tamoz 1.0.0.rc.1, Pre-release, v1.0.0-rc.1, 2026-12-07".

**6d. Gemfile, small points.** `Gemfile:46` has `gem "grpc-tools", ">= 1.83"` with no upper bound;
every other line uses `~>`. The lock file pins it to 1.83.0, so this only bites on `bundle update`.
`Gemfile:7` (`mcp`) and `Gemfile:42` (`zeitwerk`) repeat what the gemspecs already declare; harmless,
but two places to change a bound. I found no unused third-party gem: `base64`, `faraday`, `nokogiri`,
`json_schemer`, `sqlite3`, `grpc`, `google-protobuf`, `mcp` and `zeitwerk` are each declared by the gem
that requires them.

**Recommended fix (simplest).** 6c: change one word (`docs` → `documentation`). 6b: remove the
`net-http` line from the kernel gemspec or add it to the four; removing is less. 6a: add the missing
lines to the three gemspecs, remove the three unused ones after checking, and add one test: "every
`Tamoz::<Gem>` constant a gem names belongs to a gem it declares" (the scratchpad `consts.rb` is 30
lines and does this).

**How to prove the fix.** `consts.rb` prints 12 lines today and should print 0. For 6c, a one-line
assertion in `test/packaging_test.rb` that `documentation_uri` ends in `/documentation`.

### 7. "Authoritative" text lives in a "historical archive"

**What is wrong.** Three files send a reader to three different homes for the binding rules, and the
home two of them name says it is history.

**Evidence.**

- `CONTRIBUTING.md:21-22` and `:46`: "Behavioral changes must preserve the contracts in
  `docs/design-v0.1` — that package is authoritative over individual code changes."
- `docs/design-v0.1/README.md:3-6`: "Historical archive. The RubyLLM model boundary described by this
  package was superseded on 2026-08-26 … The archive is retained for provenance; its provider
  integration is not current support." Most files in the folder were last changed 2026-07-30.
- `documentation/architecture/invariants.md:3`: the published page is a summary and says "The
  authoritative, full text … lives in the design archive at `docs/design-v0.1/INVARIANTS.md`".
- `AGENTS.md` (the "Read before you touch" table) sends agents to `documentation/architecture/invariants.md`
  "then the full clause it links to", and says the decision records and policy files win.
- `docs/README.md` (Policy section) says interfaces are "governed by `design-v0.1/INVARIANTS.md` and
  the authoritative ADR catalog".

So the 61 binding clauses live inside the internal archive, in a folder whose own front page says
"historical", next to 15 design files that really are out of date. A new contributor cannot tell
which files in that folder still bind.

**Why it matters.** The invariants are the contract. They should not sit in the folder the docs call
an archive, and the contributor guide should not call the whole stale folder authoritative.

**Recommended fix (simplest).** Move the one live file: `docs/design-v0.1/INVARIANTS.md` →
`documentation/architecture/invariants-full.md` (or fold it into `invariants.md`). Update
`design:validate` and the links. Change `CONTRIBUTING.md` to name the decision records and the
invariants page, as `AGENTS.md` already does. Leave the rest of `design-v0.1/` as the archive it says it is.

**How to prove the fix.** `grep -rn "design-v0.1" CONTRIBUTING.md documentation/` returns nothing
that uses the word "authoritative".

### 8. Plan sprawl in `docs/`

**What is wrong.** `docs/` has 660 tracked files (25% of the repo's 2653) and 13 MB. The top level
holds 71 Markdown files (70 plans, bars and audits plus the index), 9 JSON evidence files and 34 folders. `docs/README.md`
already says "this archive is not a current status board", but many files still carry a live-looking
status line, and `README.md` links straight into some of them.

**Evidence: status lines that are no longer true.**

| File | Says | Reality |
|---|---|---|
| `docs/PRODUCT_EXECUTION_ROADMAP.md:3-4` | "Status: active. Current phase: A1 … P15 candidate NOT approved" (last change 2026-09-12) | `1.0.0.rc.1` was tagged 2026-12-07. `README.md:289` still links to it as the build order. `documentation/roadmap.md` is the current one. Two roadmaps. |
| `docs/QUALITY_PROGRAM.md:3-4` | "Status: ACTIVE" and, on the next line, "Retired state record (2026-11-04)" | Contradicts itself; `docs/README.md` says retired. |
| `docs/PROJECT_HANDOVER_PLAN.md` | "Status: active handover tracker" | last change 2026-08-26 |
| `docs/DESIGN_ROUNDS.md` | "Status: active" | last change 2026-08-02 |
| `docs/GAUNTLET_PROGRESS.md` | "Status: **active**" | last change 2026-08-26 |
| `docs/OBSERVABILITY_PLAN.md` | "Status: proposed. Nothing here is authorized until … ADR-044–047 are…" | Those four records are "Accepted 2026-08-10, Implementation: Complete". |
| `docs/OBSERVABILITY_DESIGN.md` | "reviewed proposal, revision 2. Not implemented." | `tamoz-observability` and `tamoz-otel` ship in rc.1. |
| `docs/OBSERVABILITY_BAR.md` | "proposed standard, not yet accepted" | same |
| `docs/TELEGRAM_COMMUNICATION_BAR.md` | "Status: proposed" | Telegram shipped; commands since renamed. |
| `docs/P6_DURABLE_SESSION_RECOVERY_PLAN.md` | "design — ready for review" | last change 2026-08-26 |
| `docs/M4_PLAN.md` | "conditionally accepted; implementation blocked on released upstream seam" | last change 2026-08-26 |
| `docs/P10_MCP_PLAN.md` to `docs/P18_CAPABILITY_HOST_PLAN.md` (9 files: P10 to P18) | "accepted for implementation (revision 3 …)" | all last changed 2026-08-02 to 2026-08-24; the gems they plan exist (`tamoz-mcp`, `tamoz-scheduler`, `tamoz-stream`, `tamoz-tools`, `tamoz-mcp-websearch` …). |
| `docs/DR1…DR5_*_PLAN.md` (5 files) | "design round — revision N" | last change 2026-08-02; the changelog lists their results as shipped. |

Reading aid for the names above: "P" plus a number (P6, P9 … P18) is a build phase of the first
roadmap, and P15 is the release phase. "M" plus a number is a milestone. "DR" plus a number is a
design round. "ADR" plus a number is a decision record.

**Classification of the top level** (from first lines and last-change dates; I did not read each file
to the end, so treat "finished" as "no sign of open work"):

- **Still active (keep at top level, 9 files):** `STUDIO_REQUESTS_PLAN.md`, `STUDIO_REQUESTS_BAR.md`,
  `RELEASE_1_0_0_RC_1_BAR.md`, `P15_RELEASE_PLAN.md` and `P15_OWNER_GATE.md` (the release bar says the
  release audit and owner gate are still to come), `ACT_UNDER_UNCERTAINTY_PLAN.md` (a future plan,
  "not scheduled"), `REQUIREMENTS_AUDIT.md`, `DEPENDENCY_REVIEW.md`, `README.md`.
- **Machine evidence that tests or scripts read (keep, but in one folder):** `requirements-manifest.json`,
  `requirements-audit.json`, `public-api.json`, `autonomy-scorecard.json`, `benchmark.json`,
  `code-quality-baseline.json`, `dependency-review.json`, `release-evaluation-manifest.json`,
  `release-rehearsal.json`, plus their Markdown twins `BENCHMARK.md`, `CODE_QUALITY.md`,
  `GRAPH_SURFACE_AUDIT.md`, `RELEASE_REHEARSAL.md`, `SECURITY_REVIEW.md`.
- **Finished, can be archived (about 45 files):** `M0.md`, `M1.md`, `M1_PLAN.md`, `M2.md`, `M2_PLAN.md`,
  `M3.md`, `M3_PLAN.md`, `M3_1_EVIDENCE_PLAN.md`, `M3_1_PHASE2_PLAN.md`, `D4_D5_UTF8_CONTRACT_PLAN.md`,
  `D8_ACTION_PLAN_DIGEST_PLAN.md`, `DR1`–`DR5` plans, `DESIGN_ROUNDS.md`, `P9`–`P14` and `P16`–`P18`
  plans, `P12_HELDOUT_PROBES.md`, `PLAN_TAMOZ_STREAM_BUILD.md` ("BAR MET 2026-08-12"),
  `COMMS_TELEGRAM_PLAN.md`, `TELEGRAM_COMMUNICATION_BAR.md`, `TELEGRAM_COMMUNICATION_FLOW_CONTRACT_2026-08-12.md`,
  `STREAM_WORKER_IMPLEMENTATION_AUDIT_2026-08-12.md`, `GEM_WIRING_PLAN_2026-09-16.md`,
  `SELF_HEALING_IMPROVEMENT_NEXT_STEPS.md`, `ADR_ROUND_4_PLAN.md` and its bar, `adr-audit-2026-08-29.md`,
  `AGENTS_MD_BAR.md`, `DOCS_REFRESH_BAR.md`, `RUBOCOP_ZERO_BAR.md`, `RULE_PROMOTION_PLAN.md` and its bar,
  `EPISODE_FRAME_PHASE_BAR.md`, `EVIDENCE_REF_PREFIXES_BAR.md`, `REPAIR_ALLOWED_INTENTS_BAR.md`,
  `REQUIREMENTS_MANIFEST_DRIFT_BAR.md`, `GAUNTLET_PROGRESS.md`, `PROJECT_HANDOVER_PLAN.md`,
  `QUALITY_PROGRAM.md`, `QUALITY_PROGRAM_STATE.md`, `evaluation-artifacts-v1.md`.
- **Superseded or contradicted by a later file:** `PRODUCT_EXECUTION_ROADMAP.md` (by `documentation/roadmap.md`
  and the release bar), `OBSERVABILITY_PLAN.md` / `OBSERVABILITY_DESIGN.md` / `OBSERVABILITY_BAR.md`
  (by the four accepted records and by `observability-self-diagnosis-2026-10-04/`),
  `P6_DURABLE_SESSION_RECOVERY_PLAN.md` and `M4_PLAN.md` (never moved past "design"/"blocked"; owner
  should say dropped or future), the Telegram trio (by `one-setup-2026-10-09/` and
  `channels-abstraction-2026-10-10/`, which renamed the commands).
- **Folders:** the 34 folders (26 of them dated) all look finished (last changes 2026-08-24 to 2026-11-04). Three pairs
  overlap: `openclaw-chat-study/` and `openclaw-chat-study-refresh/`; `subagents-2026-09-29/` and
  `subagent-topologies-2026-09-29/`; and `gem-boundary-audit-2026-08-25/` with
  `gem-boundary-implementation-2026-08-26/`. `docs/new-design/` and `docs/templates/` have no tracked
  files (empty locally). `docs/audits/001-agent-cli-rb-audit.md` is a loose file beside four dated
  audit folders.

**Why it matters.** An agent told to "read the plan" finds a file that says "active" and follows a
plan from August. The owner rule "Keep the record true" is hard to follow with 70 files at one level.

**Recommended fix (simple layout, no new tooling).**

```
docs/
  README.md            the index (already exists; shorten it)
  active/              plans and bars for work in flight (today: about 6 files)
  future/              "defer complexity" future plans (today: ACT_UNDER_UNCERTAINTY, the FUTURE_PLAN files)
  evidence/            the JSON files tests read, with their Markdown twins
  audits/              already exists
  archive/             everything finished, dated folders included, unchanged inside
  design-v0.1/         stays (checked by design:validate), minus INVARIANTS.md (finding 7)
```

One `git mv` change. The only code edits are the paths the scripts and tests use for the JSON files.
Rule going forward: a plan moves to `archive/` in the commit that meets its bar. No status headers to
maintain, because the folder is the status. Delete the two empty folders.

**How to prove the fix.** `ls docs/*.md | wc -l` prints 1. `grep -rln "^Status: active\|Status:\*\* ACTIVE" docs/archive` may print files, but nothing outside `archive/` does unless it is in `active/`.

### 9. Scripts: five with no caller, and a one-file `scripts/` folder

**Evidence.** For each of the 57 files in `script/` I searched the Rakefile, CI, `documentation/`,
`gems/`, `test/`, `bin/`, `apps/`, `.agent/`, the root Markdown files and the other scripts. Five have
no reference outside the `docs/` archive:

| Script | Lines | Last change | Mentions in `docs/` |
|---|---|---|---|
| `script/dsh_context_dump` | 206 | 2026-11-04 | 2 files |
| `script/self_investigation_eval` | 193 | 2026-11-04 | 2 files |
| `script/survey_extractions.rb` | 74 | 2026-08-07 | 4 files |
| `script/capture_phase2_receipt` | 223 | 2026-11-04 | 5 files |
| `script/thermal_real_run` | 128 | 2026-10-27 | 5 files |

These may still be useful by hand (real-model runs are run by hand by design). But
`AGENTS.md` says "Changing what a `script/*_eval` grades: run it before and after", and
`self_investigation_eval` is named in no guide, so nobody knows to run it. Eleven more have exactly
one referrer; for `script/live_alms_telegram` the only one is an old plan in
`documentation/benchmark/openclaw-chat-study/03-implementation-plan.md`.

`scripts/` (with an "s") holds one file, `scripts/start-tamoz-comms.sh`. It has no reference outside
`docs/` (16 archive files mention it). It is a three-line wrapper around `tamoz start --env-file .env`.
Two published docs name `scripts/verify_findings.rb` (`documentation/guides/agent-operator.md:343`,
`gems/tamoz-skills/README.md:36`); that path is inside a bundled skill, not this folder, so it reads
as a dead repo path.

`.agent/rules/testing.md:34` names `script/generate_legacy_session_fixture`, which does not exist; it
is in a lesson about a past failure, so it may be intended, but nothing says it was deleted.

Three more leftovers of the same kind, outside `script/`:

- `bin/tamoz-chat-probe` (last change 2026-10-10) and `bin/tamoz-stream-subscriber` (2026-08-23) have
  no reference in the Rakefile, CI, `documentation/`, `gems/`, `test/`, `script/` or the root files. The
  other four files in `bin/` have 1 to 4 referrers.
- `apps/` holds two tracked files, `apps/tamoz-agent/README.md` and `apps/tamoz-agent/app.json`. The
  JSON says `"namespace": "Tamoz::App"`, `"status": "bounded-repair-cli"` and
  `"activation_milestone": "working-slice-3"`. `grep -rn "Tamoz::App\b\|module App\b" gems/*/lib`
  returns nothing, so the namespace it names is not in the code. `test/public_api_test.rb` and
  `script/generate_requirements_manifest` read the file, so it cannot just be deleted; the labels look
  like they date from an early milestone (suspected stale, not proven).
- `mcp-arch.yaml` in the root is the enola (architecture map tool) settings file. Its name does not
  say so. Only `documentation/governance/quality.md` mentions it. A one-line comment at the top
  already explains it; no change needed beyond knowing it is not dead.

**Recommended fix.** Move `scripts/start-tamoz-comms.sh` to `script/` (or delete it: the README
already shows the `tamoz start` line). For the five orphans, the owner picks: list each in
`documentation/guides/evaluation.md` with one line on when to run it, or delete it. Write the skill
path as `skills/evidence-audit/scripts/verify_findings.rb`.

**How to prove the fix.** A test: every file in `script/` is named by the Rakefile, a test, or a file
under `documentation/`. It fails today on five names.

### 10. Dead paths in published docs

**Evidence.** 36 back-ticked repo paths in the checked doc files do not exist. Grouped:

- `documentation/operations/ux-latency-investigation/FINAL_PLAN.md` — 18 dead paths (lines 240, 260,
  299, 301, 339, 374-376, 431-436, 507-509, 597), for example `gems/tamoz-agent/lib/tamoz/agent/session.rb`
  (now in `gems/tamoz-agent-session/`), `gems/tamoz-agent/lib/tamoz/agent/comms_gateway.rb`,
  `docs/LIMITATIONS.md` (now `documentation/limitations.md`). Plus `iteration-01-simple-cli-chat.md:50`
  and `iteration-04-live-latency-runs.md:55, 70, 98`.
- `documentation/benchmark/openclaw-chat-study/` — 7 dead paths (`02-scenario-catalog-and-scoring.md:106`,
  `03-implementation-plan.md:27-29, 153`, `README.md:46-47`), for example
  `gems/tamoz-evals/lib/tamoz/evals/benchmark/openclaw_mission_runner.rb` and
  `documentation/benchmark/scoreboard/COMMUNICATION_SCOREBOARD.json`.
- `documentation/benchmark/openclaw-intelligence-study/` — 3 (`02-mission-catalog-and-scoring.md:120`,
  `03-implementation-plan.md:130`, `README.md:129`).
- `documentation/governance/coding-standard.md:58` — `gems/tamoz-agent/lib/tamoz/agent/session.rb`. This
  one matters most: it is the worked example in the coding standard, and the file moved to
  `gems/tamoz-agent-session/lib/tamoz/agent/session.rb`.
- `documentation/guides/agent-operator.md:343`, `gems/tamoz-skills/README.md:36`, `.agent/rules/testing.md:34`
  — see finding 9.

`test/documentation_tree_test.rb` passes because it checks Markdown links, not back-ticked paths.

**Why it matters.** 32 of the 36 are in dated investigations and study plans that were moved into the
published tree. They are plans, not reference. They make the published docs look stale and they are
the kind of file `docs/README.md` says belongs in `docs/`.

**Recommended fix (simplest).** Move `documentation/operations/ux-latency-investigation/` and the two
`openclaw-*-study/` plan folders back to the archive (keep in `documentation/benchmark/` only the
protocol and index files that scripts and tests read). Fix the one line in the coding standard.

**How to prove the fix.** Extend `test/documentation_tree_test.rb` with the back-ticked path check
(20 lines; the scratchpad `links.rb` has it). It fails today with 36 hits.

### 11. Decision records: all mechanical checks pass, but a quarter are "Partial"

**What is right.** Both scripts pass. Numbering has no gap: 65 records, 56 in force and 9 retired
with tombstones. Every record has a status and an implementation line.

**What is wrong.** Of the 54 records marked "Accepted", 14 say "Implementation: Partial" (about one
in four). Two more records are still "Proposed": number 60 (Partial) and number 50 (Not built). That
is 16 open records. Several are the same rules `AGENTS.md` lists as "non-negotiable":

| Record | Owner rule in `AGENTS.md` | What the record itself admits |
|---|---|---|
| 59, no backward compatibility before 1.0 | "No legacy-row readers, shims, or aliases" | "session records still tolerate the fields a pre-P8 record lacks" |
| 58, domain knowledge is data | "Domain knowledge is data, never code" | "`test/support/domain_loader.rb` still carries domain-specific branches … no test fails on domain content authored in Ruby" |
| 52, gem boundaries | "Gem boundaries are absolute … guard the boundary with a leak test" | leak tests exist for 7 gems; "other gems have no leak test yet" (25 gems) |
| 55, two-repo split | (the stream plane) | "the worker has no transport authentication: both transports bind insecure gRPC ports … TCP mode listens on all interfaces" |
| 24, real model for real runs | "Real model for real runs" | "no released real-provider result yet meets it" |
| 28, self-healing | — | "No rule is loaded in production … nothing remediates automatically yet" |
| 22, reviewed plan gate | — | "the coding work loop … lets reads, web research, and read-only delegation run before a plan is accepted" |

The other accepted records marked Partial: 9 (byte-stable request prefix), 20 (secrets: no
encryption codec ships), 23 (self-improvement promotion), 32 (scheduling: no cron), 34 (skill
identity), 61 (talk channel), 62 (one runtime, one agent). Command to list them:
`grep -n "^\*\*Implementation" documentation/adr/adr-*.md | grep -v Complete`.

Two status problems:

- Record 60 (Tamoz diagnoses itself read-only) is "**Status:** Proposed" (`documentation/adr/adr-060-…md:3`),
  dated 2026-10-04. But `CHANGELOG.md` lists its feature as shipped in rc.1 ("Read-only self-diagnosis
  (ADR-060): `tamoz diagnose` …"). A shipped feature rests on a record nobody accepted.
- Record 62 says its last step is "the owner's live runtime moves to it in P7 of `docs/one-setup-2026-10-09/PLAN.md`"
  and record 61 waits on gated real-model runs. These are owner actions, not code.

Record 55's gap is a security one and is not disclosed anywhere else: see finding 15.

**Why it matters.** "Partial" is honest and is the rule the owner set. But 16 open items with no list
and no order is a backlog nobody can see. For a 1.0 the question "which Partials block 1.0.0 final?"
has no written answer.

**Recommended fix (simplest).** One table in `documentation/adr/README.md` (or in the release plan):
each Partial record, what is missing, and "blocks 1.0 / after 1.0 / owner action". `script/adr_catalog.rb`
already parses the implementation line, so the list can be printed, not hand-kept. Ask the owner to
accept or withdraw record 60.

**How to prove the fix.** `ruby script/adr_validate.rb` gains one check: a record cited in
`CHANGELOG.md` as shipped must not be "Proposed". It fails today on record 60.

### 12. The command-line reference omits 10 verbs

**Evidence.** `gems/tamoz-agent-cli/lib/tamoz/agent/cli.rb:44-88` accepts 43 verb spellings (41
commands; `follow-up` has three spellings). Searching
`documentation/reference/cli.md` for each: `skills`, `reset`, `compact`, `think`, `verbose`, `improve`
appear 0 times; `usage`, `context`, `service`, `memory` appear once but not as a command. `reset`,
`compact`, `think`, `verbose` and `improve` are not shown as a `tamoz …` command anywhere in
`documentation/` or the README. (`skills`, `service` and `channel` are covered in guides.)

**Recommended fix.** Add the missing rows. The cheapest guard is a test: every key of
`SUBCOMMAND_HANDLERS` appears in `cli.md`. `AGENTS.md` already lists "CLI verb" as something with a
second home; this would be that home's check.

**How to prove the fix.** That test fails today on at least 6 verbs.

### 13. Small front-door gaps

- `CODE_OF_CONDUCT.md:29-32`: report "through the repository's security advisory channel or a direct
  message". No name, no address. The gemspecs already publish `opensource@ghassan.blog`
  (`gems/gemspec_helper.rb:16`); name it here. Using the security channel for conduct reports is odd.
- `SUPPORT.md:3`: "maintained by a small team"; `LICENSE` and the gemspecs name one author. Minor.
- `SUPPORT.md` asks "how you installed it", but the release bar says publishing to RubyGems is out of
  scope (`docs/RELEASE_1_0_0_RC_1_BAR.md`, "Not in scope"). The only install path is a git checkout.
  `documentation/getting-started/install.md` should say so in its first lines if it does not.
- `CHANGELOG.md:52` lists "`tamoz telegram setup|start`" under **Added** for rc.1; `CHANGELOG.md:72-74`
  (**Changed**, same release) says those commands were replaced by `tamoz setup`, `channel add` and
  `start`. The verb table has no `telegram` entry. Four **Fixed** entries (lines 101, 132, 138, 143)
  name the dead command. A reader who skims "Added" will try a command that does not exist. Rewrite
  those entries to the new command names; the release never shipped the old ones.
- `CHANGELOG.md:148-154` (**Removed**) does not list `tamoz init`, `tamoz telegram …` or `tamoz talk …`,
  which the Changed entry says are gone.
- The changelog has no link definitions at the bottom for `[1.0.0.rc.1]` and `[Unreleased]`, so the
  bracketed headings are not links.
- `LICENSE` exists in the root and in all 32 gem folders. Good.

### 14. Local clutter (ignored by git, but large)

Not committed, so not a repo defect. Reported because the owner's machine has run out of disk before.

| Path | Size | Note |
|---|---|---|
| `agenteval/sessions/` | 1.2 GB | per-trial session stores; ignored (`.gitignore`) |
| `agenteval/reports/` | 129 MB | run output; ignored |
| `coverage/` | 114 MB | ignored |
| `tmp/` | 114 MB | `tmp/talk-fixtures` 89 MB, `tmp/rubocop-raw.json` 16 MB; ignored |
| `scenario/` | empty | ignored; created by the benchmark driver |

`PROFILE.md` and `outreach/` are untracked and not ignored. A `git add -A` would commit them. If they
are private, add them to `.git/info/exclude` (local, no repo change).

`.gitignore` still carries about 25 lines of template text for RubyMotion, CocoaPods and rvm that do
not apply here. Harmless; trim when next touched.

Tracked files that look like run output: `documentation/benchmark/evidence/p1-real-run/20260816-050248/endpoint.log`
and `…/20260816-051225/endpoint.log`; and 1.7 MB of raw run JSON in
`docs/observability-self-diagnosis-2026-10-04/runs/` (four files of 352–512 KB). These are evidence,
so keeping them is a choice; gzip them or keep only the latest if size matters. No database, no gem
file, no coverage output and no `.env` is tracked (`git ls-files | grep` for those returns nothing).

### 15. A known security gap is disclosed only inside a decision record

**What is wrong.** The decision record for the two-repo split (number 55) admits a security gap in
its own header. The three pages a user reads for security say nothing about it.

**Evidence.**

- `documentation/adr/adr-055-two-repo-authority-split.md:6`: "Implementation: Partial — the worker has
  no transport authentication: both transports bind insecure gRPC ports, the socket's permissions are
  left to the process umask, and TCP mode listens on all interfaces".
- The code agrees: `gems/tamoz-stream/lib/tamoz/stream/worker_server.rb:80` calls
  `add_http2_port(address, :this_port_is_insecure)`, and `:84` builds the address as
  `"0.0.0.0:#{@port || 0}"` when no socket is given.
- `SECURITY.md` ("Current boundary", 8 bullet points) has no bullet about it.
  `grep -n -i "grpc\|insecure\|authenticat" SECURITY.md documentation/architecture/security-model.md`
  returns nothing.
- `documentation/limitations.md`: `grep -n -i "authenticat\|insecure\|all interfaces"` returns
  nothing; the page's stream section (line 201 on) covers other stream gaps only.
- `SECURITY.md` ("Known gaps") says of the limitations page: "It is bound to the measured release
  audit, so it cannot fall silently behind the product." For this gap it has.

**Why it matters.** Anyone who starts the episode worker in TCP mode opens a port on every network
interface that accepts unauthenticated calls to an agent that can edit files and run checks. The
project knows this (it is written in the record). A release candidate's security policy should say
it in the place users look. This finding is about the missing words, not about the code; the code
side belongs to the stream auditor.

**Recommended fix (simplest).** Add one bullet to `SECURITY.md` and one section to
`documentation/limitations.md`: what is unauthenticated, that socket mode with a private directory is
the supported way, and that TCP mode is for development on a trusted host only. No code change is
needed to make the docs true.

**How to prove the fix.** `test/documentation_surface_test.rb` already has
`test_limitations_discloses_every_measured_release_blocking_gap` (line 86). Add the simpler rule next
to it: every decision record whose implementation line contains "authentication", "insecure" or
"secret" and is not "Complete" must be named in `documentation/limitations.md`. It fails today on
record 55.

### 16. The README's "Evidence" section points at release evidence from August

**What is wrong.** The README of the release candidate presents release evidence as current. The
files it links were made for the alpha, four months before the release candidate.

**Evidence.**

- `README.md:282-283`: "`docs/RELEASE_REHEARSAL.md` records a clean-clone rehearsal on a pinned
  toolchain outside the development checkout." `docs/release-rehearsal.json:4-5` says
  `"generated_at": "2026-08-06T07:47:44Z"` and `"candidate_commit": "66bc8193…"`. The release
  candidate was tagged 2026-12-07 at commit `b9b95ce3`. No rehearsal of the release candidate is recorded.
- `docs/release-evaluation-manifest.json:13` and `:18` pin `"version": "0.1.0.alpha.1"`, and line 4
  pins an older `candidate_commit`. The release bar says so openly
  (`docs/RELEASE_1_0_0_RC_1_BAR.md`, "Known, deferred to the P15 re-pin", where P15 is the release
  phase): the rehearsal script's pin step "reports divergence until it is re-pinned". So this part is
  known and deferred; it is still open.
- `README.md:285-289`: "The authoritative design is committed under `docs/design-v0.1/`" (the folder
  that calls itself a historical archive, finding 7) and "the build order and active phase are in
  `docs/PRODUCT_EXECUTION_ROADMAP.md`" (the file that still says the release candidate was not
  approved, finding 8).
- `README.md:261`: "Release status is machine-readable, not a claim in prose." That sentence is
  true only if the machine-readable files are for this release.

**Why it matters.** The README is the first page a visitor reads. Its evidence paragraph is the
project's main claim to being careful. Three of its four links lead to files that are out of date or
that say something different from the release.

**Recommended fix (simplest).** Until the release audit is redone, say so in the README in one
sentence: "the rehearsal and the evaluation manifest were recorded for `0.1.0.alpha.1`; they are
re-run before 1.0.0 final". Point the roadmap link at `documentation/roadmap.md`. Drop the word
"authoritative" from the design-archive link.

**How to prove the fix.** A test that reads `docs/release-rehearsal.json` and
`docs/release-evaluation-manifest.json` and fails when their version or commit is not the current
one, unless the README contains the "recorded for" sentence. It fails today.

## What is good here

- Every class name written in back-ticks in the root files, the gem READMEs, the guides, the
  reference and the rule files exists in the code (79 files checked by script; 0 real misses).
- Both decision-record scripts pass, with no numbering gap and 618 checked citations.
- All 32 gems share one version, one gemspec helper, MIT license, a `LICENSE` and `README.md` each,
  `rubygems_mfa_required`, a Ruby and a RubyGems floor. The Gemfile lists all 32.
- The files list is an allow-list (`lib/**/*.rb`, named data folders, `LICENSE`, `README.md`). Tests
  cannot ship: `tamoz-evals/test` and `tamoz-talk/test` are outside every pattern. Each gem's data
  folder (`policy/`, `migrations/`, `prompts/`, `skills/`, `assets/`, `diagnosis/`, `data/`,
  `contracts/`) is matched by a declared pattern.
- `test/packaging_test.rb` builds and installs gems in a clean place (15 tests), and
  `test/dependency_isolation_test.rb` checks what each gem loads (15 tests).
- The channel adapter gems (`tamoz-telegram`, `tamoz-talk`) are optional on purpose: the command-line
  gem loads them lazily and prints "not installed" (`channel_kinds.rb:17-22`), and a test forbids any
  gem from depending on them.
- `Gemfile.lock` is committed with checksums; every third-party gem has a version bound.
- No dead Markdown link in 157 checked files. CI actions are pinned by commit hash.
- `.gitignore` explains why each project-specific entry exists.

## Not checked (be honest)

- I did not run `rake ci`, `rake ci_full`, any generator, or any real model.
- I did not build the gems. Packaging claims come from reading the helper, the gemspecs and the test
  names, not from a build.
- I did not read every plan in `docs/` to the end. The classification in finding 8 uses first lines,
  status lines and last-change dates.
- I did not check each "Partial" decision record against the code; I report what the records say
  about themselves. I did not look for accepted records marked "Complete" that the code breaks.
- Outside facts: I confirmed only that a GitHub pre-release exists for the tag (`gh release list`).
  I did not check that GitHub security advisories are switched on, that the e-mail address works, or
  that the provider really refuses the model name in finding 4.
- The "declared but unused" dependencies in finding 6a are from a text search and are suspected, not proven.
- I did not open `outreach/` or `PROFILE.md`, and did not read `.env`.
- Earlier audits (`docs/repo-quality-audit-2026-08-20/`, `docs/DOCS_REFRESH_BAR.md`,
  `docs/adr-audit-2026-08-29.md`) were not re-read line by line, so I cannot say for each finding
  whether it is "still open since" one of them.
