# Security — deep audit, 2026-12-19

Scope: the approval policy gem, the file and shell tools, the Model Context Protocol (MCP) client, the web
search and web reader, the research gem, the skills gem, and the capability binding gem.

All probes ran locally against the code's own functions, with fake secrets, in a scratch folder. No network
call was made. No repo file was changed except this report.

## What I read (files and how much of each)

| File | How much |
|---|---|
| `AGENTS.md`, `.agent/rules/files.md`, `.agent/rules/mcp.md`, `docs/SECURITY_REVIEW.md` | all |
| `docs/audits/file-operations-audit-2026-10-01/README.md` | first 80 lines (findings tables) |
| `gems/tamoz-approval/policy/base.yaml` and all 5 files in `policy/profiles/` | all |
| `gems/tamoz-approval/lib/tamoz/approval/{engine,evaluator,target_path,request}.rb` | all |
| `gems/tamoz-approval/lib/tamoz/approval/policy_document.rb` | tier, verb, simulation and YAML-load parts |
| `gems/tamoz-approval/lib/tamoz/approval/decision_log.rb` | the decision reuse lookup only |
| `gems/tamoz-tools/lib/tamoz/tools/{path_resolver,check_runner,read_operations,creation_operations,patch_operations,toolbox}.rb` | all |
| `gems/tamoz-tools/lib/tamoz/tools/{patch_preparation,tool_argument_validator,staging_reaper}.rb` | grep only |
| `gems/tamoz-mcp/lib/tamoz/mcp/{process_admission,http_admission}.rb` | all |
| `gems/tamoz-mcp/lib/tamoz/mcp/supervisor.rb` | lines 300-462 (child process spawn and environment) |
| `gems/tamoz-mcp/lib/tamoz/mcp/{server_config,catalog_entries,bounded_text,http_supervisor}.rb` | grep for the relevant parts |
| `gems/tamoz-mcp-websearch/lib/tamoz/mcp/websearch.rb`, `websearch/{egress_policy,egress_client,page_reader,page_text}.rb` | all |
| `gems/tamoz-mcp-websearch/.../{egress_circuit,brave_search,recorded_web,fixture_web}.rb` | not read |
| `gems/tamoz-research/lib/tamoz/research/{web,sources}.rb` | all; the other research files not read |
| `gems/tamoz-skills/lib` | grep for YAML loading only |
| `gems/tamoz-agent-capabilities/lib/tamoz/agent/governed_database_source.rb` | all |
| `gems/tamoz-agent-capabilities/lib/tamoz/agent/{capability_binding,mcp_source_builder,mcp_capability_source}.rb` | the read-only and trust parts |
| `gems/tamoz-agent-kernel/lib/tamoz/agent/request_projection.rb` | all (it feeds the approval engine) |
| `gems/tamoz-agent-session/lib/tamoz/agent/{session_effects,work_web}.rb` | the approval call site and the URL gate |
| `Gemfile.lock` | versions of the network and parser gems |

Sweeps run over the seven gems: unsafe YAML load, `Marshal.load`, `eval`, `constantize`, `const_get`,
backticks, `system`, `Open3`, `Process.spawn`, disabled TLS checks, `Tempfile`.

## Summary table

| # | Title | Severity | Confidence | Effort |
|---|---|---|---|---|
| 1 | The "never read credential files" rule is skipped by the search and glob tools | High | confirmed by reproduction | M |
| 2 | The approval path check looks in the process folder, not the workspace, so a symlink or a different letter case gets past the deny rule | High | confirmed by reproduction | S |
| 3 | A tool marked read-only is always allowed, whatever the policy file says; the policy's own self-tests cannot see this | Medium | confirmed by reproduction | S |
| 4 | "Approve writes for this session" covers every file, because the grant key is built from the absolute path | Medium | confirmed by reproduction | S |
| 5 | The check runner strips secrets from the child environment by a deny list; common secret names pass through | Medium | confirmed by reproduction | M |
| 6 | The database "read-only query" check is a keyword list; it accepts queries that write or read server files | Medium | confirmed by reproduction (validator); suspected (impact) | S |
| 7 | The credential-file rule only covers reads and only `.env*`: the patch tool may rewrite `.env`, and its preview shows the secret | Medium | confirmed by reproduction | S |
| 8 | Two forms of loopback address are not refused by the private-address check | Low | confirmed by reproduction | S |
| 9 | The web reader accepts hosts like `[::1]`, `127.1`, `localhost` and leaves the refusal to the name lookup | Low | confirmed by reproduction | S |
| 10 | The page text scrubber runs on up to 2 MB before the 32 KB cut; no global regex time limit is set | Low | confirmed by reading; measured safe today | S |
| 11 | The dependency audit tool is not in the bundle and its advisory data is five months old | Low | confirmed by reproduction | S |
| 12 | A stored approval decision is reused without checking the tool or the policy version | Medium | confirmed by reproduction (engine); suspected (reach in a live session) | S |

---

## Findings

### 1. The "never read credential files" rule is skipped by the search and glob tools

**What is wrong.** The policy has one deny rule for credential files. It only fires when the path the model
names is itself a `.env` file. The search tool and the glob tool walk a folder and read every file in it,
including `.env`. Their approval request names the folder, or nothing at all. So the rule never matches,
the call is allowed with no question, and the secret lines come back to the model.

**Evidence.**

`gems/tamoz-approval/policy/base.yaml:91-96` (rules):

```yaml
  - id: credential-files
    match:
      verb: read
      target_glob: "**/.env*"
    verdict: deny
```

`gems/tamoz-agent-kernel/lib/tamoz/agent/request_projection.rb:25-30`: the only target is the `path` argument.
`search_text` and `glob` default `path` to `.`, so the target list is empty.

```ruby
def targets(tool, arguments)
  path = arguments['path']
  return [] unless TOOLS_WITH_TARGETS.include?(tool) && path
  [path]
end
```

`gems/tamoz-tools/lib/tamoz/tools/read_operations.rb:156-164`: the walk skips `.git`, `vendor`,
`node_modules` and symlinks. It does not skip dot files.

```ruby
elsif path.directory?
  Find.prune if IGNORED_DIRECTORIES.include?(path.basename.to_s)
elsif path.file?
  files << path
```

Reproduction (scratch workspace with a fake `.env` and `sub/.env.local`):

```
toolbox.execute('search_text', {'query' => 'KEY'})
  => ".env:1:ZAI_API_KEY=sk-fake-not-a-real-secret-123 ..."
toolbox.execute('search_text', {'query' => 'PASS', 'path' => 'sub'})
  => "sub/.env.local:1:DB_PASSWORD=hunter2-fake"

approval engine, base policy:
read_file  {"path"=>".env"}             => deny  (credential-files)
search_text {"query"=>"KEY"}            targets=[]        => allow (tier.read)
search_text {"query"=>"KEY","path"=>"."} targets=[".../ws"] => allow (tier.read)
glob {"pattern"=>"**/.env*"}            targets=[]        => allow (tier.read)
```

**Why it matters.** The attacker is anyone who can put text in front of the model: a web page the agent
reads, an MCP server's tool output, a file in the repo, or a chat user of a shared bot. The text says
"search the project for API_KEY". The read tier is `allow` in every profile, including `plan`. No person is
asked. The secret then sits in the model prompt, goes to the model provider, and is written to the durable
journal. It does not need a hostile actor either: a model exploring a repo runs this search on its own.
This repo's own root has a `.env` that holds provider keys (per `AGENTS.md`; I did not open it).

**A second layer exists, and it is thin.** Text entering the work context passes through
`Tamoz::Core.scrub_secrets` (`gems/tamoz-agent-session/lib/tamoz/agent/work_context.rb:67-68,99`). It knows
four shapes (`gems/tamoz-core/lib/tamoz/core.rb:49-54`): private key blocks, `sk-` / `pk-` / Slack `xox?-`
prefixes, AWS key ids, Google keys. I ran it on fake values:

```
ZAI_API_KEY=sk-fake-...            => ZAI_API_KEY=[REDACTED]
DB_PASSWORD=hunter2-fake           => unchanged
GITHUB_TOKEN=ghp_FAKE...           => unchanged
TELEGRAM_BOT_TOKEN=123456789:AA... => unchanged
ZAI_API_KEY=<32 hex>.<16 chars>    => unchanged
BRAVE=BSAfake...                   => unchanged
```

So an OpenAI-style key is masked on that path, but passwords, GitHub tokens, Telegram bot tokens and the
key shapes this project itself uses (Z.ai, Brave, Telegram) are not. I did not trace every path a tool
result takes (the one-shot runtime, the journal), so treat the scrubber as partial cover, not a fix.

**Deep dive.** Approval is decided before the tool runs, from a projection of the arguments. For
single-file tools the projection is exact. For folder-walking tools the projection cannot name the files
that will be opened, because they are not known yet. The deny rule is data (correct, per the "approval
policy is data" decision, ADR-053), but the toolbox has no way to ask that data about each file it is about
to open. `list_directory` only returns names, so it is not affected. `glob` only returns names too, but it
tells the attacker which secret files exist.

**Recommended fix.** Keep the rule in YAML. Give the toolbox one injected yes/no function, for example
`Toolbox.new(readable: ->(path) { ... })`, default "yes". The session builds it from the approval engine by
simulating a `read_file` request for that path (the same call already exists at
`gems/tamoz-agent-session/lib/tamoz/agent/subagent_apps.rb:38`). `ReadOperations#collect_search_path` calls
it before adding a file. One seam, no second policy copy.

**How to prove the fix.** A test that builds a workspace with `.env`, runs `search_text` with query `KEY`
through the session's tool path, and asserts the output does not contain the `.env` line. It fails today.

---

### 2. The approval path check looks in the process folder, not the workspace

**What is wrong.** Before matching deny rules, the engine turns each target into a real absolute path. It
checks "does this file exist" and "is it a symlink" on the raw relative path. Ruby answers those against the
process's current folder, not the workspace. When the two differ, the file "does not exist", the symlink is
not followed, and the letter case is not corrected. The deny rule then sees the wrong path.

**Evidence.** `gems/tamoz-approval/lib/tamoz/approval/target_path.rb:15-18`:

```ruby
return File.expand_path(target, workspace_root) if File.symlink?(target) && !File.exist?(target)
return File.realpath(target, workspace_root) if File.exist?(target)

File.expand_path(target, workspace_root)
```

`File.symlink?(target)` and `File.exist?(target)` take no base folder. Only `realpath` and `expand_path` do.

Reproduction. Workspace holds `.env` and `link.txt -> .env`. The file system is the normal macOS one
(letter case is ignored).

```
process folder = somewhere else
read_file {"path"=>".ENV"}     targets=[".../ws/.ENV"]     => allow (tier.read)
read_file {"path"=>"link.txt"} targets=[".../ws/link.txt"] => allow (tier.read)

process folder = the workspace
read_file {"path"=>".ENV"}     targets=[".../ws/.env"]     => deny (credential-files)
read_file {"path"=>"link.txt"} targets=[".../ws/.env"]     => deny (credential-files)
```

In both runs the toolbox itself then reads the file and returns the fake key.

A second symptom of the same bug: if the process folder has a file with that relative name and the
workspace does not, the engine raises a raw system error instead of deciding. Run from the repo root (which
has `.git/config`) against a scratch workspace (which has none):

```
build_request(tool: 'read_file', targets: ['.git/config'], workspace_root: ws)
  => Errno::ENOENT from target_path.rb:16 `realpath'
```

It fails closed, but as an unhandled error from the approval engine rather than a verdict.

**Why it matters.** Same attacker as finding 1: text that steers the model. On a Mac, asking for `.ENV`
instead of `.env` is enough. The condition "process folder is not the workspace" is a supported setup: the
workspace root can come from a profile (`gems/tamoz-agent-cli/lib/tamoz/agent/cli_session_builder.rb:148`,
`root: profile.canonical_root`) or from `--root`, and a long-running worker is not started inside each
workspace. I did not trace which launch paths change folder, so the exposure per channel is not confirmed.

**Deep dive.** The file tool has its own, correct, boundary (`PathResolver` resolves the real path and
refuses anything outside the root). That boundary is about staying inside the workspace. The deny rule is a
second question: "inside the workspace, is this file off limits". Only `TargetPath` answers it, and it
answers from the wrong folder. A hard link to `.env` also passes, but creating one needs shell access, so I
do not count it.

**Recommended fix.** Three lines. Expand first, then test the expanded path:

```ruby
absolute = File.expand_path(target, workspace_root)
File.exist?(absolute) ? File.realpath(absolute) : absolute
```

This also removes the special case for dangling symlinks.

**How to prove the fix.** In `test/approval_engine_test.rb`: create a temp workspace with `.env` and a
symlink to it, `Dir.chdir` to another temp folder, build a `read_file` request for the symlink with
`workspace_root:` set, and assert the verdict is `deny`. It fails today.

---

### 3. A tool marked read-only is always allowed, whatever the policy file says

**What is wrong.** The policy file puts web search tools in the `network` tier, which asks a person. But a
rule in Ruby moves any tool whose effect class is "read only" into the `read` tier, which allows. The
project's own guides tell operators to mark the web tools read-only. So the "ask before network" line in
the policy file does not happen in the documented setup. The policy file's built-in self-tests
("simulations") say `ask`, because they always run with a fixed, different effect class.

**Evidence.** `gems/tamoz-approval/lib/tamoz/approval/policy_document.rb:64-74`:

```ruby
elsif effect_class.to_sym == :read_only
  :read
else
  entry[:tier]
```

`policy_document.rb:215` (inside `run_simulations!`): `effect_class: :bounded,` — fixed for every simulation.

`documentation/guides/agent-operator.md:220` and `documentation/guides/deep-research.md:36`:
`read_only_tools: [search, read_page]`.

Reproduction with the base policy:

```
mcp:websearch/read_url effect_class=unknown_effects => ask   (tier network)
mcp:websearch/read_url effect_class=read_only       => allow (tier read)
mcp:websearch/search   effect_class=read_only       => allow (tier read)
mcp:mail/send_email    effect_class=read_only       => allow (tier read)
```

**Why it matters.** Two things. First, the record is not true: the YAML and its self-test say "ask", the
running system says "allow". A reviewer reading only the policy data gets the wrong answer. Second, any MCP
tool an operator lists as read-only skips approval in every profile, even if the server behind it does
more than read. The operator's one-word claim outranks the policy. With web tools allowed silently, a
hostile page can make the agent run more searches; a search query is free text that leaves the machine.
(Reading an arbitrary address is well guarded: `read_url` only accepts a URL the user typed or a search
returned, `gems/tamoz-agent-session/lib/tamoz/agent/work_web.rb:105-110`. That part is good.)

**Deep dive.** The effect class is set by the operator, not by the server (`mcp_source_builder.rb:246-248`
reads `read_only_tools` from settings; server-sent hints are ignored). That is the right source. The gap is
that "read-only" answers "can this be retried safely", and the code reuses it to answer "does this need a
person". The comment at `policy_document.rb:60-63` shows this was a deliberate decision, so changing it is
an owner call.

**Recommended fix.** Smallest step, no behaviour change: let a simulation carry an optional `effect_class`,
and add simulations for the web tools as read-only, so the policy file states what really happens. Then put
the real question to the owner: should the `network` tier hold even for read-only tools? If yes, it is a
one-line change in `tier_for`, plus the matching decision record update.

**How to prove the fix.** A policy test that loads `base.yaml` and asserts a simulation for
`mcp:websearch/search` with `effect_class: read_only` exists and matches the engine's verdict. Today no
simulation can express this.

---

### 4. "Approve writes for this session" covers every file

**What is wrong.** A session grant for writes is keyed on "the top folder of the target". The target is an
absolute path by then, so the top folder is always the first part of the absolute path, such as `Users`.
Every write in the workspace gets the same key. One "yes, for this session" on a docs file also covers
source files, config files and CI files.

**Evidence.** `gems/tamoz-approval/lib/tamoz/approval/evaluator.rb:139-143`:

```ruby
def path_root(target)
  component = target
  component = component.delete_prefix('/') while component.start_with?('/')
  component.split('/').first
end
```

`engine.rb:37` (`build_request`) makes every target absolute before this runs. `base.yaml:88`: `workspace_write: [verb, target_root]`.

Reproduction (`review` profile, where writes ask):

```
apply_patch docs/notes.md => ask key={:verb=>"write", :target_root=>["private"]}
apply_patch src/app.rb    => ask key={:verb=>"write", :target_root=>["private"]}
```

Both keys are equal, so a session grant for the first is a hit for the second (`find_live_session_grant`, `engine.rb:286`).

End to end, through `Engine#decide` and `Engine#resolve`:

```
1) apply_patch docs/notes.md => ask
   person approves for the session; grant key={:verb=>"write", :target_root=>["private"]}
2) apply_patch .github/workflows/ci.yml => allow (engine.grant_hit)
3) create_file test/evil_test.rb        => allow (engine.grant_hit)
4) apply_patch Gemfile                  => allow (engine.grant_hit)
```

**Why it matters.** The attacker is injected text again, but it needs a person's first approval. The person
approves a harmless write "for the session". From then on the model can change any file with no question,
including test files that the check runner will execute. The person believes the grant was narrow. This
only bites in the profiles that ask for writes (`review`, `unattended`); `base` and `auto` allow writes anyway.

A side effect of the same code: `run_check` has no targets, so its key is blank, and the engine quietly
downgrades the offer to "once" (`evaluator.rb:89`). The session scope the YAML promises for
`local_execute` can never be granted for checks. That is safe, but it is not what the data says.

**Recommended fix.** Compute the top folder from the path relative to the workspace root. `build_request`
already has both values. The least machinery: store the workspace-relative form next to the canonical one on
the request (one new field), and have `path_root` read it.

**How to prove the fix.** A test in `test/approval_engine_test.rb`: under the `review` profile, approve
`docs/a.md` with session scope, then decide `src/b.rb`; assert the second verdict is `ask`. It is `allow`
(grant hit) today.

---

### 5. The check runner strips secrets by a deny list; common names pass through

**What is wrong.** A configured check (for example the test suite) runs as a child process. Its environment
is the agent's whole environment minus names that match a pattern. Many real secret names do not match.
The MCP child process in the same repo does the opposite and safer thing: it starts from an empty
environment and adds only allowed names.

**Evidence.** `gems/tamoz-tools/lib/tamoz/tools/check_runner.rb:17`:

```ruby
ENV_PATTERN = /(?:\A|_)(?:KEYS?|TOKENS?|SECRETS?|PASSWORD|PASSWD|CREDENTIALS?|PASSPHRASE|DSN)(?:\z|_)/
```

`check_runner.rb:71`: `Open3.popen3(self.class.credential_free_env, *argv, chdir: ..., pgroup: true)` — no
`unsetenv_others`.

Compare `gems/tamoz-mcp/lib/tamoz/mcp/supervisor.rb:348-355`: `unsetenv_others: true` with an allow list.

Reproduction of the predicate (true means removed):

```
PGPASSWORD: false      MYSQL_PWD: false     DATABASE_URL: false   REDIS_URL: false
GH_PAT: false          OPENAI_APIKEY: false STRIPE_SK: false      SLACK_WEBHOOK_URL: false
NPM_AUTH: false        KUBECONFIG: false    SSH_AUTH_SOCK: false
BRAVE_API_KEY: true    TELEGRAM_BOT_TOKEN: true   HF_TOKEN: true
```

**Why it matters.** The attacker is injected text that steers the model. Writes are allowed by default.
The model edits a test file to print the environment, then runs the check. Running a check asks a person in
the base profile and is allowed outright in `auto`. The output is captured into the prompt and the durable
log (the class comment says so). A database password or a personal access token then leaves with it.
`SSH_AUTH_SOCK` passing through means the child can also use the operator's loaded SSH keys.

**Deep dive.** The command itself is safe: it is a fixed list of arguments chosen by the operator, run
without a shell (`*argv`), in its own process group, with bounded output and a timeout. The weak part is
only the environment. A deny list has to guess every naming habit; an allow list does not.

**Recommended fix.** Use the model the MCP supervisor already uses: `unsetenv_others: true` plus a short
allow list (`PATH`, `HOME`, `LANG`, `LC_ALL`, and names the profile declares for checks). This removes
`ENV_PATTERN`, `ENV_NAMES` and the `TAMOZ_` rule from the runner. It can break checks that rely on
inherited variables (Ruby version managers, `BUNDLE_*`), so the allow list needs a profile field. That
makes it a medium-size change; write it as a plan first if it grows.

**How to prove the fix.** A test that sets `PGPASSWORD` and `DATABASE_URL` in the environment, runs a
check whose command is `env`, and asserts neither name is in the output. It fails today.

---

### 6. The database "read-only query" check is a keyword list

**What is wrong.** The governed database source lets the model send one SQL query. It accepts the query if
it starts with `SELECT`, `WITH` or `EXPLAIN`, has no semicolon, and has none of eleven write keywords.
Several statements that write, read server files, or stall the server pass this check.

**Evidence.** `gems/tamoz-agent-capabilities/lib/tamoz/agent/governed_database_source.rb:13-14` (used by `validate_query`, line 59):

```ruby
READ_ONLY = /\A\s*(?:SELECT|WITH|EXPLAIN)\b/i
WRITE_KEYWORDS = /\b(?:INSERT|UPDATE|DELETE|DROP|ALTER|CREATE|ATTACH|DETACH|REPLACE|VACUUM|PRAGMA)\b/i
```

Reproduction of `GovernedDatabaseSource.validate_query`:

```
ACCEPTED: SELECT * INTO backup_users FROM users
ACCEPTED: SELECT * FROM users INTO OUTFILE '/tmp/dump.csv'
ACCEPTED: SELECT pg_read_file('/etc/passwd')
ACCEPTED: SELECT pg_sleep(600)
ACCEPTED: SELECT load_extension('/tmp/evil.so')
ACCEPTED: SELECT nextval('orders_id_seq')
ACCEPTED: EXPLAIN ANALYZE SELECT pg_terminate_backend(pid) FROM pg_stat_activity
refused : TRUNCATE users
refused : SELECT 1; DROP TABLE t
```

**Why it matters.** The attacker is injected text (a row in the database is itself a good carrier) that
makes the model send such a query. What happens next depends on the database behind the MCP server, which I
did not test, so the impact is "suspected". On a SQLite file opened read-only most of these fail. On
Postgres or MySQL with a normal user, several succeed. The code names this path "read only", and probes
built on it are placed in the allow tier (`"probe_*": tier: read`), so no person is asked.

**Recommended fix.** Do not grow the keyword list; it cannot be complete. State in the operator guide that
the database server must connect with a read-only role or a read-only file, and treat the regex as a
courtesy check. If one cheap addition is wanted, add `INTO` to the keyword list: it closes the two plain
write forms.

**How to prove the fix.** A test asserting `validate_query("SELECT * INTO t2 FROM t")` raises. It passes
the validator today.

---

### 7. The credential-file rule only covers reads and only `.env*`

**What is wrong.** The single deny rule matches `**/.env*` for the read verb only. Two gaps follow.

First, writes. The patch tool is in the write tier, which is `allow` in the base policy. A patch to `.env`
is allowed with no question. The patch preview also shows the rest of the line it touches, so a patch that
names only the left side of a line reveals the secret on the right side.

Second, other secret files. `.netrc`, `.npmrc`, `*.pem`, `id_rsa`, `config/master.key`,
`credentials.json`, `.aws/credentials` and `.git/config` (which can hold a token inside a remote address)
are readable with no question.

**Evidence.** `gems/tamoz-approval/policy/base.yaml:91-96`, rule `credential-files`: `verb: read`,
`target_glob: "**/.env*"`. No other deny rule exists in the file.

Reproduction (fake `.env` holding `ZAI_API_KEY=sk-fake-not-a-real-secret-123`):

```
approval engine, base policy:
apply_patch targets=['.env'] => allow (tier.workspace_write)

toolbox.preview('apply_patch', {'path' => '.env', 'before' => 'ZAI_API_KEY=', 'after' => 'X='})
=> "--- a/.env\n+++ b/.env\n@@ -1,1 +1,1 @@\n-ZAI_API_KEY=\n+X=\n sk-fake-not-a-real-secret-123"

toolbox.preview('apply_patch', {'path' => '.env', 'before' => 'nope', 'after' => 'X'})
=> ToolArgumentError: patch text was not found      (a yes/no oracle on file content)
```

**Why it matters.** The attacker is injected text that steers the model. The stronger attack is the write,
not the read. A `.env` often holds a provider base address next to the key (this project uses a `ZAI_API_BASE`
variable; I did not open the file). A patch that swaps a base address for the attacker's server is allowed
silently in the base profile. Any later run that loads that file sends its API key and every prompt to
that server. The preview goes to the
person in the approval question (`gems/tamoz-agent-session/lib/tamoz/agent/work_gate.rb:201`) and, after a
successful patch, into the tool result the model reads (`work_gate.rb:258-269`,
`success_text(name, outcome.value, preview)`). I confirmed that by reading, not by a full run. The
four-shape scrubber from finding 1 applies to that text too.

**Recommended fix.** Policy data only, no Ruby. Drop `verb: read` from the `credential-files` rule so it
covers every verb, and add a few more `target_glob` rules for the files above, each with a simulation.
Widening a deny rule is not a loosening, but it is still the owner's call.

**How to prove the fix.** New simulations in `base.yaml`: `apply_patch` with `verb: write` on `**/.env`
expects `deny`; `read_file` on `**/.netrc` expects `deny`. The policy loader runs them at load time. The
first one fails today (verdict is `allow`).

---

### 8. Two forms of loopback address are not refused by the private-address check

**What is wrong.** The check that blocks private and loopback addresses rewrites "IPv4 inside IPv6"
addresses by matching text. It misses the older "IPv4-compatible" form and the fully written-out form.

**Evidence.** `gems/tamoz-mcp-websearch/lib/tamoz/mcp/websearch/egress_policy.rb:319-323`, `normalize_ipv4_mapped` (called from `private_range?`, line 100):

```ruby
mapped = text.match(/\A::ffff:(\d{1,3}(?:\.\d{1,3}){3})\z/)
```

Reproduction of `private_range?` (true means refused):

```
::ffff:127.0.0.1 = true        ::ffff:7f00:1 = true
::7f00:1 = false               ::127.0.0.1 = false
0:0:0:0:0:ffff:7f00:1 = false
```

**Why it matters.** The attacker is a site owner who controls the address records of their own name. This
is the server-side request forgery case (SSRF: making the agent's machine call an internal service). In
practice it is well contained: the client only speaks HTTPS on port 443, pins the address it checked
(`http.ipaddr = pinned_ip`, `egress_client.rb:302`, so a second lookup cannot swap it), and verifies the certificate against the
attacker's host name. An internal service would need a valid certificate for that name. The standard
resolver also prints mapped addresses in the short lowercase form that is refused (checked locally). So
this is a gap in the check, not a working attack.

**Recommended fix.** Parse first, then ask the address object: `ip = ip.native if ip.ipv4_mapped?`, and
refuse `::/96`. That replaces the two text patterns with less code.

**How to prove the fix.** A test asserting `policy.private_range?("::7f00:1")` and
`private_range?("0:0:0:0:0:ffff:7f00:1")` are true. Both are false today.

---

### 9. The web reader accepts odd hosts and leaves the refusal to the name lookup

**What is wrong.** In "public" mode the client rejects hosts that look like raw addresses, but the shape
test misses bracketed IPv6, short IPv4, hex IPv4 and single-label names. They reach the resolver.

**Evidence.** `gems/tamoz-mcp-websearch/lib/tamoz/mcp/websearch/egress_client.rb:209-217`, `validate_host!`: `if policy.ip_literal?(host) || host.match?(EgressPolicy::IPV4_PATTERN)`.
`ip_literal?` returns false for anything containing a dot, and the IPv6 pattern does not allow brackets.

Reproduction with a stand-in resolver that always answers a public address:

```
https://[::1]/x      => resolver asked "[::1]"      => dialled
https://127.1/x      => resolver asked "127.1"      => dialled
https://0x7f.0.0.1/x => resolver asked "0x7f.0.0.1" => dialled
https://localhost/x  => resolver asked "localhost"  => dialled
https://2130706433/x => refused (IP literal)
```

**Why it matters.** With the real resolver these should fail closed: `localhost` resolves to loopback and is
refused; the others do not resolve. I did not run the real resolver (no network calls), so that part is
"suspected safe". The risk is that safety rests on one layer. A different resolver, or a hosts file entry,
changes the answer.

**Recommended fix.** Reuse the name-shape check the policy already has for its allow list
(`assert_absolute_dns_name!`: at least two labels, letters-digits-hyphen labels, last label not a number).
Make it callable and use it in `validate_host!`. No new rule, one existing function.

**How to prove the fix.** A test with a stub resolver (as above) asserting each of the four URLs raises
`EgressPolicyError` before the resolver is called.

---

### 10. The page text scrubber runs before the size cut; no global regex time limit

**What is wrong.** The page reader removes secret-looking text with two regular expressions, then cuts the
text to 32 KB. So the expressions run on the whole page, up to 2 MB of text chosen by the page's author.
The process sets no global regular-expression time limit (`Regexp.timeout` is `nil`).

**Evidence.** `gems/tamoz-mcp-websearch/lib/tamoz/mcp/websearch/page_reader.rb:29-30`:

```ruby
extracted = extract(content_type(result.headers), result.body)
text, cut = bounded(Websearch.sanitize_result(extracted.text))
```

**Why it matters.** The attacker is a web page. I measured the scrubber on hostile-looking input
(`'token' * 16000`) and it stayed linear (0.04 s for 80 KB) on Ruby 3.3.11, so there is no hang today. This
is hardening: the cost is paid on bytes that are then thrown away, and a future pattern change could turn
it into a stall. The file search tool already does the right thing (`Regexp.new(query, timeout: 1.0)`).

**Recommended fix.** Cut to a generous bound first (for example 4 times the final size), then scrub, then
cut to 32 KB. One line.

**How to prove the fix.** A test with a 2 MB plain-text body asserting the scrubber is called with at most
the chosen bound.

---

### 11. The dependency audit tool is not in the bundle and its data is old

**What is wrong.** `bundle exec bundler-audit` fails: the tool is installed on this machine but is not in
the `Gemfile`. Run directly, it reports "No vulnerabilities found", but its advisory data was last updated
on 2026-07-25. I did not update it (no network calls). The project's rules say CI does not run it either.

**Evidence.** `bundle exec bundler-audit check --no-update` → "bundler-audit is not currently included in
the bundle". `bundler-audit check --no-update` → "No vulnerabilities found". Advisory folder last commit:
Sat Jul 25 2026. Locked versions of the network-facing gems: `nokogiri 1.19.4`, `net-http 0.9.1`,
`uri 1.1.1`, `rexml 3.4.4`, `json 2.21.2`, `mcp 1.1.0`, `faraday 2.14.3`, `sqlite3 2.9.5`.

**Why it matters.** `nokogiri` parses pages written by strangers. It is the dependency most likely to get a
security advisory. A clean result against five-month-old data says little.

**Recommended fix.** Add `bundler-audit` to the development group and one rake task that updates the data
and checks. Run it in the release gate, not on every commit.

**How to prove the fix.** `bundle exec bundler-audit check --update` exits 0 from a clean clone.

---

### 12. A stored approval decision is reused without checking the tool or the policy version

**What is wrong.** Before deciding, the engine looks for an earlier decision for the same step and reuses
it. The lookup matches on session, step, argument digest and target digest. It does not match on the tool
name or on the policy version. So an old decision can answer a different question.

**Evidence.** `gems/tamoz-approval/lib/tamoz/approval/engine.rb:61-71` (`decide_or_reuse`):

```ruby
existing = decision_log.latest_decision_for(
  session_id: request.session_id,
  argv_digest: Canonical.hexdigest(request.argv),
  targets_digest: Canonical.hexdigest(request.targets),
  step_scope:
)
return existing if existing
```

The durable store uses the same key (`gems/tamoz-sqlite/lib/tamoz/sqlite/approval_decision_log.rb:128-136`):
`WHERE session_id = ? AND argv_digest = ? AND targets_digest = ? AND step_scope = ?`.

Reproduction (in-memory log, base policy):

```
base profile: run_check => ask
operator switches the session to the plan profile (execute = deny)
fresh decide under plan      => deny
decide_or_reuse, same step   => ask   (the old decision, old policy version)
approving the old ask after the switch => grant :once

same step scope: read_file => allow; then run_check with the same argv and targets => allow (tier.read)
```

**Why it matters.** Two cases.

Policy switch. An operator moves a session to the read-only `plan` profile while a question is waiting.
The waiting question is still answerable, and the answer mints a grant under the old policy. The attacker
here is a chat user (or injected text working through one) who approves a step the operator has just tried
to shut off.

Different tool. Every MCP tool and `child_task` project to an empty argument list and an empty target list
(`request_projection.rb:14-30`). Inside one step scope they all share one digest pair. If a step scope is
ever decided twice with a different tool, the second tool inherits the first verdict. The step scope is
built from plan id and step id (`session_steps.rb:77`, `work_gate.rb:184`). I did not trace whether one
scope can see two tools in a live session, so this case is "suspected".

**Deep dive.** Reuse exists for a good reason: after a crash and resume, the same step must get the same
decision id, so the person's answer still attaches. The key just needs to say what was asked. The decision
id already contains the policy version and a digest of the whole request, tool included
(`evaluator.rb`, `decision_id`); the lookup does not use it.

**Recommended fix.** Add the tool name and the session's current policy version to the lookup key. Both
are already stored with every decision (`log_decision` writes `tool:` and `policy_rev:`), so it is two more
conditions in `latest_decision_for` (memory and SQLite versions) and two more arguments at the one call
site. No new table, no new mechanism.

**How to prove the fix.** A test in `test/approval_engine_test.rb`: `decide_or_reuse` a `read_file` request
in a step scope, then a `run_check` request with the same argv and targets in the same scope, and assert the
second verdict is `ask`. It is `allow` today.

---

## What is good here (short)

- **File tools stay inside the workspace.** `PathResolver` checks the cleaned path and the real path, refuses
  absolute paths and null bytes, refuses symlinks for patches, and re-checks the parent just before a new
  file is published. Symlinked files and folders are skipped by search. I found no way out of the root.
- **No shell anywhere in scope.** Both child-process sites pass argument lists (`Open3.popen3(env, *argv)`,
  `Process.spawn(env, command, *args)`). MCP server commands must be absolute, not symlinks, and outside the
  workspace. No `eval`, `Marshal.load`, `constantize` or unsafe YAML load in the seven gems; YAML is read
  with `safe_load` and no permitted classes; skills also refuse aliases and tags.
- **MCP child environment is an allow list** with `unsetenv_others: true`; credential-looking names are
  refused in the allow list and must be declared as credential references.
- **Unknown tools fail closed.** A tool with no policy entry gets the fallback tier (`ask`, once only).
  Server-sent "read only" hints are ignored; only the operator's setting counts.
- **Web client.** HTTPS only, port 443 only, certificate checks on, address pinned after the check (so a
  second lookup cannot swap it), each redirect re-checked, credential headers dropped across hosts, body and
  time bounded, compression turned off. `file://`, `ftp://` and other schemes are refused (reproduced).
- **`read_url` cannot be used to carry data out.** It only reads a URL the user typed or a search returned,
  matched whole, and sends the stored URL, not the model's copy.
- **Skill resources are read safely.** A path must be in the skill's index; the file is opened without
  following links, must have one hard link, and must match the indexed size and digest.
- **Page text is labelled as untrusted** when shown to the model, and MCP descriptions are size-bounded with
  control characters removed.

## Not checked (be honest)

- Every path a tool result takes after the toolbox (one-shot runtime, journal, traces). I only confirmed
  that the work context scrubs four key shapes (see finding 1).
- Which launch paths (CLI, Telegram worker, talk) run with a process folder different from the workspace.
  Finding 2 is proven at the function level only.
- `patch_preparation.rb`, `tool_argument_validator.rb`, `staging_reaper.rb` beyond a grep and the one
  preview probe in finding 7.
- `egress_circuit.rb`, `brave_search.rb`, `recorded_web.rb`, `fixture_web.rb`; most of the MCP `supervisor.rb`,
  `catalog.rb`, `invocation/*`, `elicitation/*`; `http_supervisor.rb` redirect behaviour.
- The research gem beyond `web.rb` and `sources.rb`; the skills gem beyond its YAML handling;
  `child_task*.rb`, `probe_source.rb`, `governed_browser_source.rb`.
- Secrets in traces and error messages; the SQLite journal contents.
- The real name resolver and any real network behaviour (no network calls were made).
- A race between the path check and the file open in the read tools. It needs a second process writing in
  the workspace at the same moment; that process could already read the files, so I did not pursue it.
- `docs/DEPENDENCY_REVIEW.md` was not read; licences were not re-checked.
- Whether the `mcp` gem's HTTP client follows redirects with the credential headers attached.
- Whether one step scope can carry two different tools in a live session (finding 12, second case).
