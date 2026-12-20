# Skills, tools and research — deep audit, 2026-12-19

This pass had about ten minutes. I spent it on the tools gem, as the brief said to do when time is short.
Every finding in the summary table was reproduced by calling the real code against a temporary folder.
The skills gem, the research gem and the child-task record were barely read. See "Not checked".

## What I read

| File | How much |
|---|---|
| `AGENTS.md` | all |
| Summary table of `12-tool-servers-skills-harness.md` | all |
| `gems/tamoz-tools/lib/tamoz/tools/patch_preparation.rb` | all |
| `gems/tamoz-tools/lib/tamoz/tools/patch_operations.rb` | all |
| `gems/tamoz-tools/lib/tamoz/tools/read_operations.rb` | all |
| `gems/tamoz-tools/lib/tamoz/tools/check_runner.rb` | all |
| `gems/tamoz-tools/lib/tamoz/tools/toolbox.rb` | lines 95-231 and the size limits |
| `gems/tamoz-tools/lib/tamoz/tools/tool_argument_validator.rb` | search hits only |
| `gems/tamoz-research/lib/tamoz/research/ledger.rb` | lines 60-110 |
| `gems/tamoz-research/lib/tamoz/research/{text,web,budgets}.rb` | search hits only |
| `gems/tamoz-agent-capabilities/lib/tamoz/agent/child_task.rb` | lines 16-27, 97-108, 164-285 |
| `gems/tamoz-skills/lib/tamoz/skills/collisions.rb` | all |
| The rest of `gems/tamoz-skills` | not read |

## Summary table

| # | Title | Severity | Confidence | Effort |
|---|---|---|---|---|
| 1 | One file that is not valid text makes every text search in that folder fail | High | confirmed by reproduction | S |
| 2 | The check time limit does not apply when the check leaves a background process behind | High | confirmed by reproduction | S |
| 3 | The list form of a patch silently edits the first of two matches; the single form refuses | Medium | confirmed by reproduction | S |
| 4 | A line longer than 50 KiB can never be read, and the tool tells the model to repeat the same call | Medium | confirmed by reproduction | S |
| 5 | The "file has not changed since you read it" check on a patch is optional | Medium | confirmed by reproduction | S |
| 6 | Small faults: overlapping matches, the diff card, silent search limits, line-ending hint, a research question settled by one self-declared "primary" source | Low | mixed, stated per item | S |

## Findings

### 1. One file that is not valid text makes every text search in that folder fail

**What is wrong.** The text search walks every file under the folder. When it meets a file whose bytes are not
valid UTF-8 text (a picture, a compiled file, a font), it raises an error. That error stops the whole search.
Files that are too big are skipped quietly, so the two cases are handled in opposite ways.

**Evidence.** `gems/tamoz-tools/lib/tamoz/tools/read_operations.rb:169-173`:

```ruby
content = path.read(encoding: Encoding::UTF_8)
unless content.valid_encoding?
  relative = path.relative_path_from(toolbox.root)
  raise ToolArgumentError, "#{relative}: file is not valid UTF-8 text"
end
```

The loop that calls it, lines 87-95, only rescues a slow pattern and file-system errors, so this error escapes.

Reproduction (a folder with `a.txt` holding `y = 2`, then one 6-byte picture file added):

```
search before binary            => "a.txt:2:y = 2"
search with binary file present => RAISED Tamoz::Core::ToolArgumentError: img.png: file is not valid UTF-8 text
```

**Why it matters.** Almost every real project has a picture or a compiled file under 64 KiB somewhere. In such a
project a search from the top folder never returns a result. The error is reported as "your arguments are wrong",
so the model changes the query and tries again, and fails again. Its only way out is to search one sub-folder at a
time and hope none holds a picture.

**Recommended fix.** Skip the file, the same way line 167 skips a file that is too big: `return [] unless
content.valid_encoding?`. Keep the error only when the search target is that one file.

**How to prove the fix.** A test that writes `lib/one.rb` and a small file with the bytes `\x89PNG\xff\xfe`, runs
`search_text` on `.`, and expects the match in `lib/one.rb`. It raises today.

### 2. The check time limit does not apply when the check leaves a background process behind

**What is wrong.** The time limit only wraps "wait for the main process to exit". After that, the runner waits
for the two output readers to finish, with no limit. A reader finishes only when every process holding the output
pipe has closed it. If the check started a background process (a test server, a file watcher, a build daemon) and
then exited, the runner waits for that background process, however long it lives.

**Evidence.** `gems/tamoz-tools/lib/tamoz/tools/check_runner.rb:77-85`:

```ruby
begin
  status = Timeout.timeout(toolbox.check_timeout) { wait_thread.value }
rescue Timeout::Error
  timed_out = true
  terminate_group(wait_thread.pid, wait_thread)
ensure
  stdout_text = stdout_reader.value
  stderr_text = stderr_reader.value
end
```

Reproduction, check command `sh -c 'sleep 6 & echo done'`, time limit 1 second:

```
outcome=exit_0 took 6.0s with check_timeout=1
```

The check is reported as a clean exit, yet the call blocked six times longer than the limit. With a process that
never exits, it blocks for ever.

**Why it matters.** A project's test command that leaves a helper running (very common with database or browser
helpers) freezes the agent's turn with no error and no timeout. The worker thread is held, and the lease on the
turn can run out while nothing is logged. The process is also never cleaned up on the normal-exit path: only the
timeout path kills the process group.

**Recommended fix.** The child already runs in its own process group (`pgroup: true`). Once the main process has
exited, kill what is left of the group before joining the readers: call `Cancellation::ProcessGroup.signal(pid,
'KILL')` in the `ensure`, ignoring "no such process". That one line fixes both the hang and the leftover process.

**How to prove the fix.** A test with the check `['sh', '-c', 'sleep 30 & echo done']` and a 1-second limit that
asserts the call returns in under 3 seconds with the output `done`. It takes 30 seconds today.

### 3. The list form of a patch silently edits the first of two matches; the single form refuses

**What is wrong.** A patch has two forms. The single form (`before`, `after`) refuses when the "before" text is
found more than once. The list form (`replacements: [...]`) only checks that there are *at least* as many matches
as entries. So one entry whose text appears twice is accepted, and the first match is edited.

**Evidence.** `gems/tamoz-tools/lib/tamoz/tools/patch_preparation.rb:97-101` (list form):

```ruby
occurrences = bytes.scan(before_bytes).length
raise ToolArgumentError, 'patch text was not found' if occurrences.zero?
if occurrences < group.length
```

against line 117 (single form): `raise ToolArgumentError, "patch text is ambiguous: found #{occurrences}
occurrences" if occurrences > 1`.

Reproduction on a file `x = 1\ny = 2\nx = 1\n`:

```
single ambiguous                     => RAISED ToolArgumentError: patch text is ambiguous: found 2 occurrences
compound one entry, two occurrences  => "Applied a.txt\nreplacements: 1\n..."
file is now                          => "x = 9\ny = 2\nx = 1\n"
```

**Why it matters.** The model means to change the second `x = 1` (say, inside another method). It uses the list
form, the tool says "Applied", and the wrong line was changed. Nothing tells the model. The safety rule that the
single form enforces can be walked around by wrapping the same request in a list.

**Recommended fix.** In `build_compound`, require an exact count: refuse unless `occurrences == group.length`,
with the same "ambiguous" message. Then both forms follow one rule, and `build_single` can become a call to
`build_compound` with one entry, which removes the duplicated counting code.

**How to prove the fix.** A test that sends one list entry whose text appears twice and expects
`ToolArgumentError`. It applies the patch today.

### 4. A line longer than 50 KiB can never be read, and the tool tells the model to repeat the same call

**What is wrong.** A ranged read keeps whole lines until 50 KiB is used. If the first line of the window is itself
longer than 50 KiB, zero lines are kept. The answer then says "continue with offset N", where N is the offset the
model just used. The whole-file read cannot help: it refuses any file over 64 KiB and says "read it by range".

**Evidence.** `gems/tamoz-tools/lib/tamoz/tools/read_operations.rb:132-135` and `:126`:

```ruby
def bounded(lines)
  used = 0
  lines.take_while { |line| (used += line.bytesize + 1) <= MAX_RANGE_BYTES }
end
...
return ["... truncated; continue with offset #{first + shown.length}"] if shown.length < window.length
```

Reproduction, a 3-line file whose line 2 is 60,000 characters, read with offset 2:

```
File: long.txt
sha256: 34f9a2...
lines: 2-1 of 3
... truncated; continue with offset 2
```

Note also the header "lines: 2-1", a range that ends before it starts.

**Why it matters.** Minified scripts, one-line JSON files and some lock files have such lines. The model follows
the instruction, gets the same answer, and loops until its turn budget is spent. It also cannot skip the line and
learn what is in it.

**Recommended fix.** Always show at least one line. When the first line does not fit, show it cut at the byte
limit with a short note ("line N cut at 50 KiB"), so the next offset moves forward by one.

**How to prove the fix.** A test that reads such a file at the long line and asserts the "continue with offset"
number is greater than the offset asked for. It is equal today.

### 5. The "file has not changed since you read it" check on a patch is optional

**What is wrong.** The tool description tells the model that the file digest "must come from current read_file
evidence". The code does not require it. If the model leaves the digest out, the tool reads the file's digest
right now and uses that as the "expected" value, so the check always passes.

**Evidence.** `gems/tamoz-tools/lib/tamoz/tools/tool_argument_validator.rb:135`: `return unless
arguments.key?('expected_sha256')`, and `gems/tamoz-tools/lib/tamoz/tools/patch_operations.rb:39-44`:

```ruby
def resolved_arguments(arguments)
  return arguments if arguments.key?('expected_sha256')

  state = Toolbox.observe(toolbox.root.join(arguments.fetch('path'))).fetch('state')
  arguments.merge('expected_sha256' => state)
end
```

Reproduction: `apply_patch` with only `path`, `before`, `after` returned `Applied b.txt`.

**Why it matters.** The digest is what stops a patch from landing on a file that changed after the model (or the
person who approved the change) last saw it. A model that forgets the field loses that protection without any
sign. I did not trace who else calls `resolved_arguments`; if the approval preview depends on it, that caller
should pass the digest it observed, by name.

**Recommended fix.** Make the digest required in the validator and delete `resolved_arguments`. That is less code
and makes the description true. Also note that this method joins the path to the root directly instead of using
the path resolver the rest of the gem uses; I did not check whether that matters.

**How to prove the fix.** A test that sends a patch with no digest and expects `ToolArgumentError`. It applies
today.

### 6. Small faults

- **Overlapping matches are not seen as ambiguous** (confirmed by reproduction). `patch_preparation.rb:115` counts
  with `scan`, which does not count overlaps. In a file `aaa`, the text `aa` matches at two places but is counted
  once; the patch was applied and gave `ba`. Rare in practice; note it, do not build for it.
- **The diff card has a wrong header and a stray blank line** (confirmed by reproduction).
  `patch_preparation.rb:46` writes the counts of changed lines only, though context lines are added below it, and
  the start line is not moved back by the context. When the replaced text ends just before a line break,
  `context_after` (line 137) yields an empty first line. Output seen: `@@ -2,1 +2,1 @@`, then ` x = 9`, `-y = 2`,
  `+y = 3`, a blank context line, ` x = 1`. A person approving the change reads a slightly wrong picture.
- **Search limits are silent** (confirmed by reading). `read_operations.rb:88` stops at 100 results and line 151
  stops the walk at 2,000 files, and neither adds a "truncated" note. The file-name search (line 69) and the
  folder listing (line 77) do add one. A model that sees exactly 100 results, or "No matches." in a big project,
  cannot tell the search was cut short. Fix: add the same one-line note.
- **No line-ending hint on a whole-file read** (confirmed by reproduction of the failure, reading for the rest).
  A ranged read says "(CRLF line endings)" at line 119; a whole-file read at lines 38-43 does not. A patch whose
  "before" text uses plain line breaks then fails on such a file with only "patch text was not found".
- **An empty file reads as "lines: 1-0 of 0"** (confirmed by reproduction). Harmless, but odd.
- **A research question counts as answered on one self-declared "primary" claim** (confirmed by reading, not
  run). `research/ledger.rb:103`: `claims.any?(&:primary) || ...uniq.length >= 2`. The mark is read straight from
  the child's own answer at `research/sources.rb:80`: `primary: raw['primary'] == true`. Nothing checks it. So one
  child model can settle a question alone by writing `"primary": true` beside any source, and the "two
  independent hosts" rule is skipped. Whether that is the intended design is an owner question; if not, the
  simplest fix is to decide "primary" from a list of hosts in the research brief, which is data the user accepts.
  Sub-domains (`m.example.com` and `example.com`) also count as two independent hosts under the second half of
  the rule.

## What is good here

- Patches work on bytes and are written through one atomic replace, so a crash cannot leave half a file.
- The single patch form refuses both "not found" and "found twice" with clear messages.
- Offsets are checked: offset 0 is refused with a clear message, and an offset past the end says how many lines
  the file has.
- The check runner strips secret-looking environment variables and caps output per stream; it keeps draining
  output after the cap, so a noisy check cannot block on a full pipe.
- A slow search pattern is cut off after one second and reported as such.
- In the research gem, two addresses that differ only by `www.` or by letter case count as one host when deciding
  whether a claim has two independent sources (`text.rb:24`).
- Two skills with the same name never shadow each other silently. `skills/collisions.rb:26-37` leaves the name
  unbound unless the operator has named the winning source, and records a rejection for a binding that matches
  nothing.
- A child task that has finished cannot change state again. `child_task.rb:20-26` gives the finished states
  (completed, failed, unknown) an empty list of next states, so a second result raises instead of overwriting
  the first. I did not check how the dispatcher reacts to that error.

## Not checked

Be clear about this: most of my area was not audited.

- **Skills gem (`gems/tamoz-skills`): only the name-collision file was read.** Open questions from the brief
  remain open: a malformed skill file, whether the catalog is read again on every turn, versioning, how a skill
  is verified before loading.
- **Research gem: about fifty lines read.** I did not check budget arithmetic, how hits are de-duplicated,
  or how a verdict is decided beyond the two-hosts rule. I did not confirm whether its outside calls go through
  the effect journal (the record every outside or non-repeatable call must pass through, ADR-016). `web.rb`
  looked like a pure parser of JSON it is handed, but I only saw its method names.
- **Child tasks: the record's state changes and limit checks were read, the dispatcher was not.** A child that
  never finishes, and what the dispatcher does when a result arrives twice, were not examined. The depth and
  concurrency checks (`child_task.rb:234-246`, `:267-272`) were read but not run.
- In the tools gem: `capability_host.rb`, `creation_operations.rb`, `staging_reaper.rb`, `path_resolver.rb`,
  `tool_policy_normalizer.rb`, `inventory_projection.rb`, `check_receipt.rb` and most of
  `tool_argument_validator.rb` were not read.
- Patches on files that are not valid text and on files over 64 KiB were read (both are refused) but not run.
- No test suite was run. All scratch scripts were deleted and no process was left running.
