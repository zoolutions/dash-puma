# dash-puma

Puma reports to dash: a Puma plugin (`plugin :dash`) that keeps a JSON stats file current inside the
container, and a Rack middleware that sends `Server-Timing: queue;dur=<ms>`. The runtime side of
[zoolutions/dash](https://github.com/zoolutions/dash) (umbrella zoolutions/dash#225); dash reads the file
with one `docker exec <container> cat`.

Project instructions for every agent: Claude Code (`CLAUDE.md` imports this file); Grok, Cursor,
Copilot and Codex read this file directly. Claude's workflow comes from the `flow` and `ruby-gem`
plugins (`.claude/settings.json`), which act on the facts in `## Workflow` below.

## Tech Stack

- **Ruby**: >= 3.2 (CI 3.2–4.1) | **Puma**: >= 7.0, < 11 (CI 7.0.0, ~> 7, ~> 8) | **Rack**: >= 2.2
- **Runtime dependencies**: Puma and Rack only — no Rails, no Zeitwerk, no network library
- **Testing**: Minitest (plain `Minitest::Test`, `minitest/mock`)
- **Linting**: rubocop-rails-omakase

## Critical Rules

### Never Do

1. **NO `Puma.stats`, `Launcher#stats`, `Runner#stats` or `Server#stats`** — each resets Puma's max counters (`WorkerHandle#reset_max`, `Server#reset_max`) for every other reader. Read through non-resetting readers; `test/source_test.rb` proves `backlog_max` survives
2. **NO Puma internals outside `Dash::Puma::Source`** — `instance_variable_get` on the launcher, runner or server lives in that one file, so a Puma release changes one file
3. **NO bare `Puma` inside `module Dash::Puma`** — it resolves to `Dash::Puma`; write `::Puma`
4. **NO listener, socket, token or HTTP endpoint** — the file is the only interface; signals stay dash's job
5. **NO breaking change to the stats file without bumping `schema`** — dash reads it; fields are only added
6. **NO exception out of the reporter loop** — a failed tick is logged to stderr and retried; reporting never takes the master down. Nothing in `Reporter#stop` may take a Mutex (Puma calls it from its SIGTERM trap). Never stop on `before_restart`: Puma fires it for phased restarts and reforks in a master that keeps running
7. **NO new runtime dependency** — the gem ships into production bundles

### Always Do

1. **TDD**: a failing test first, seen failing for the right reason
2. **Every Puma-internal reader is tested against real Puma classes** (`test/source_test.rb`), and the CI matrix keeps the 7.0.0 floor
3. **Write files atomically**: a temp file in the same directory, then `File.rename`
4. **Keep the README's schema table in step** with `StatsWriter#payload`

## Commands

```bash
bundle exec rake                       # tests + RuboCop
bundle exec rake test                  # tests (unit + the real-Puma cluster integration test)
bundle exec ruby -Itest test/source_test.rb   # one file
PUMA_VERSION="~> 7.0" bundle update puma      # resolve another Puma line (Gemfile.lock is not committed)
bundle exec rubocop --parallel         # lint
bin/release [patch|minor|major|X.Y.Z] # release (see Release flow)
bin/labels validate | sync | infer <paths>
```

## Architecture

```
lib/puma/plugin/dash.rb        `plugin :dash` → Reporter.attach(launcher, background: in_background)
lib/dash/puma/reporter.rb      the loop in Puma's master: sweep old temp files, tick every interval, stop on after_stopped
lib/dash/puma/stats_writer.rb  Source → schema-1 payload (pure) + atomic write of stats.json and booted
lib/dash/puma/source.rb        the ONLY reader of Puma internals (runner, workers, server, options)
lib/dash/puma/memory.rb        /proc/<pid>/smaps_rollup → rss_bytes, pss_bytes
lib/dash/puma/settings.rb      DASH_PUMA_STATS, DASH_PUMA_BOOTED, DASH_PUMA_INTERVAL
lib/dash/puma/queue_time.rb    Rack middleware: Server-Timing queue;dur=<ms>
lib/dash/puma/railtie.rb       inserts QueueTime at 0 (loaded from lib/dash-puma.rb, which Bundler.require loads)
lib/dash/puma/cli.rb           exe/dash-puma stats [--json] [--path PATH]
```

The background block runs in Puma's master after the app loads and before workers fork, so workers
never carry the thread.

## Labels

Every pull request carries exactly one `type` label and at least one `area` label from
`.github/labels.yml` — never a `status` label. `/flow:plan` labels the issue, `/flow:lfg` copies the
issue's `type` and `area` labels onto the PR. Without an issue, the type comes from the change's
conventional-commit prefix and the areas from `bin/labels infer $(git diff --name-only origin/main...HEAD)`.
Labels change in the manifest and reach GitHub with `bin/labels sync`, never through the UI. Rules:
`.github/LABELS.md`. `bin/labels` + `.github/LABELS.md` are the shared labels kit (canonical copy in
docs-kit): never edit them in place.

## Release flow

`bin/release`, `rakelib/release.rake` and the shared jobs of `.github/workflows/release.yml` are the
zoolutions release kit, byte-identical across the gems (canonical copy in docs-kit, `script/release-kit
sync`): change them there or nowhere. dash-puma-only steps go in `release:preflight` /
`release:prepare` hooks in the `Rakefile` (none today).

`bin/release <v>` → `rake release[X.Y.Z]` bumps `lib/dash/puma/version.rb`, commits, pushes `main` and
creates the `vX.Y.Z` GitHub release; `release.yml` tests, builds, Sigstore-signs and trusted-publishes
to RubyGems (environment `rubygems`). Never `gem push` by hand, never `git push --tags`.

Before the first release a human registers the RubyGems pending trusted publisher for `dash-puma`
(workflow `release.yml`, environment `rubygems`).

## Workflow

- **Verify:** `bundle exec rubocop --parallel` · `bundle exec rake test` · after `.github/**`: `actionlint` and `zizmor .github/workflows/`
- **Specs:** fast loop `bundle exec ruby -Itest <test file>`; full suite `bundle exec rake test` (seconds; the integration test boots a real Puma on a free port); another Puma line `PUMA_VERSION="~> 7.0" bundle update puma`; two worktrees at once: yes; Takt jobs (`takt.yml`, image `.devcontainer/`) `takt run test`, `takt run lint`
- **CI:** `CI` workflow — `RuboCop`, `Gem build` (`--strict`, as the release builds), `GitHub Actions audit`, `Tests (Ruby 3.2|3.3|3.4|4.0|4.1, Puma ~> 7.0|~> 8.0)` and `Tests (Ruby 3.2, Puma 7.0.0)`; no ruleset or required checks yet, so every check must be green before merge; full suite on the PR; failure report none
- **Review bot:** cubic
- **Merge:** squash — `gh pr merge <PR> --squash --delete-branch`
- **PR contract:** `## Summary` (`Closes #N`), `## Test plan`; labels per `## Labels`; plain Markdown body, `--body-file` for long ones
- **Conflicts:** `CHANGELOG.md` — both sides' bullets under `[Unreleased]`, by category; `lib/dash/puma/version.rb` — main's (only `bin/release` bumps it); `README.md` schema table — both sides' rows, in payload order
- **Worktree setup:** `bundle install`; undo none
- **Release:** `bin/release <v>`; changelog `CHANGELOG.md`, heading `## [X.Y.Z] - YYYY-MM-DD` under `## [Unreleased]`; prep: register the RubyGems trusted publisher before the first release; lockfiles none (`Gemfile.lock` is not committed); docs none; human: a person cuts the first release, 0.1.0, after registering the trusted publisher
- **Main health:** `gh run list --workflow ci.yml --branch main --event push --limit 1 --json conclusion,headSha`
- **Upstream:** libraries we own `zoolutions/*` (dash, dash-proxy); Puma is a third party: draft only, the operator files it; scrub none
- **Bench:** none (the writer ticks every 2 s; reason about allocations per tick, no bench suite is invented)

## Agent commands

Plugins (`.claude/settings.json`): `/flow:lfg`, `/flow:plan`, `/flow:follow-through`, `/flow:finish-prs`,
`/flow:github-review-pr` (`-failures`, `-comments`), `/flow:review-pr`, `/flow:tdd`, `/flow:debug-flaky`,
the `flow:fable-validator` agent; `/ruby-gem:release`, `/ruby-gem:perf`.

**Models.** Sessions run on `opus` with `fable` as the advisor (`.claude/settings.json`); consult it
before choosing an approach, a public API or schema field, a dependency, anything irreversible, and
when a failure repeats. Every spawned agent names its `model:`; one that does not runs on `sonnet`
(`CLAUDE_CODE_SUBAGENT_MODEL`), never on the session's model.
