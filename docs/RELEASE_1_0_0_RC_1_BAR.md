# Release 1.0.0.rc.1 — quality bar

**Task:** cut the first 1.0 release candidate · **Owner:** ghassan · **Size:** S · **Set:** 2026-12-07 (before the change)
**Plan:** this file · **Governing ADRs / invariants:** ADR-059 (stays in force: an rc is pre-1.0) · **Branch:** release-1.0.0-rc.1

## 0. Outcome and fence

**Outcome:** every gem, the worker's reported version, the tests that pin it, the README, CHANGELOG and the
current documentation say `1.0.0.rc.1`; `main` carries it and is tagged `v1.0.0-rc.1` with a GitHub pre-release.

**Not in scope:** 1.0.0 final, retiring ADR-059, publishing to RubyGems, the P15 release audit and owner gate
(`docs/P15_RELEASE_PLAN.md`). The working archive under `docs/` (audits, reviews, pinned evidence such as
`docs/release-evaluation-manifest.json`) keeps the version it recorded; so do the evidence fixture's subject version in
`test/evidence_artifact_test.rb` and the M0 subject literal in `script/generate_m0_fixtures`.

**Pins the version moves (regenerated, not hand-edited):** the evaluator version is inside
`gems/tamoz-evals/baselines/m0/baseline.result.json` (`script/generate_m0_fixtures`); the gem versions are inside
the sealed build fingerprint, so `documentation/benchmark/BENCHMARK_PROTOCOL.json` changes only its
`sealed_build_digest` (`script/generate_benchmark_protocol`) and `test/benchmark_protocol_test.rb` pins the new file
SHA; `test/sqlite_trace_recorder_test.rb` pins the new lease-release manifest digest. This is the reviewed protocol
update AGENTS.md asks for; nothing in `agentic-stream` pins either digest (grep, 2026-12-07).

**Known, deferred to the P15 re-pin:** `docs/release-evaluation-manifest.json` pins `evaluator.version` and
`subject.version` at `0.1.0.alpha.1` (and an older `candidate_commit`), so `script/release_rehearsal`'s
release-evaluation-pin step reports divergence until it is re-pinned with
`script/generate_release_evaluation_manifest --input-manifest PATH --accept`. That needs the caller-owned runner
input manifest and is part of the P15 rehearsal, not this cut. No test in `ci_full` compares the version.

**Pre-existing, not this change:** `test/benchmark_holdout_test.rb#test_generation_is_seed_deterministic` fails on
origin/main: `documentation/benchmark/holdout-pin/` pins protocol SHA `3b2555…`, stale since the graph-v5 protocol
change (ca03c5bf). Re-pinning the holdout is its own reviewed update. The C-locale talk and rule-promotion errors
above are likewise red at origin/main.

**Owner decisions:** 2026-12-07 (owner) — ship `1.0.0.rc.1`, not `1.0.0`, so ADR-059 stays untouched; release via
PR → merge → tag → GitHub Release.

## 1. Seam

| # | Question | Answer |
|---|---|---|
| 1.1 | Seam | Each gem's `version.rb` `VERSION` literal (lockstep, hand-synced); `bin/tamoz-stream-worker` `worker_version:` |
| 1.2 | Existing mechanism | None replaces it; the literal is the convention every gem README names |
| 1.3 | Blast radius | Gemspecs read `VERSION`; `Gemfile.lock` path specs; tests that pin the string (packaging, dependency isolation, stream worker) |

## B. Function

| # | Row | Check | Status |
|---|---|---|---|
| B1 | No `0.1.0.alpha.1` left outside the archive, the changelog history and the evidence fixture | `grep -rn 0.1.0.alpha.1` minus the fenced paths | PASS |
| B2 | Packaged gems install and report `1.0.0.rc.1` | `test/packaging_test.rb`, `test/dependency_isolation_test.rb` in `ci_full` | PASS (UTF-8 `rake test` 3528 runs, 0 F/E) |

## D. Gates

| # | Row | Check | Status |
|---|---|---|---|
| D1 | Full gate, C locale | `LANG=C LC_ALL=C bundle exec rake ci_full`, then each stage by name | PASS for this change: `test` 18 errors (talk checks/controls/fixtures, rule-promotion authority: US-ASCII decoding), all reproduced on a detached origin/main; `test_slow` only the pre-existing holdout pin below; proto, architecture, docs green |
| D2 | Full gate, UTF-8 | `LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 bundle exec rake ci_full`, then each stage by name | PASS for this change: `test` 3528 runs 0 F/E; `test_slow` all green but the pre-existing holdout pin; proto, architecture (`enola check` vs origin/main baseline), docs green |
| D3 | GitHub CI `test` | PR checks | |

## E/F. Simplicity and records

| # | Row | Check | Status |
|---|---|---|---|
| E1 | Version change only; no new mechanism | diff review; `enola check` vs an origin/main baseline: no structural change | PASS |
| F1 | README, CHANGELOG, compatibility and roadmap state rc status and that ADR-059 still holds | reviewer | PASS |

## Review log

| Reviewer | Findings | Resolution |
|---|---|---|
| Fresh subagent (Sonnet), 2026-12-07, pin delta | None above low; confirmed the sealed digest moves only through `Gemfile.lock`, the protocol SHA matches, no missed pin of the old digests, holdout drift pre-exists | Holdout recorded above |
| Fresh subagent (Sonnet), 2026-12-07 | High: release-evaluation pin version diverges. Low: CHANGELOG "everything below" wording; "stable" in concepts.md; README line length | Pin: recorded above as deferred to the P15 re-pin. CHANGELOG wording fixed. Others left (cosmetic, not false) |

## Loop log

| Iteration | Changed | Rows still failing |
|---|---|---|
| 1 | Version bump, docs | D2: three version-bearing pins (m0 baseline, sealed build digest, lease trace digest) |
| 2 | Regenerated the three pins; CHANGELOG wording | D3 (CI pending) |
