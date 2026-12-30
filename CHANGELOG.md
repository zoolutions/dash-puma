# Changelog

All notable changes to this project are documented in this file. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.1] - 2026-12-30

### Fixed

- Rails initializers that insert middleware at position zero no longer add its runtime to the
  reported queue time.

### Changed

- CI runs the suite on Ruby 3.2 to 4.1.

## [0.1.0] - 2026-12-13

### Added

- `plugin :dash`: Puma's master keeps `/tmp/dash-puma/stats.json` (schema 1) and a one-line `booted`
  file current, written atomically every 2 seconds (`DASH_PUMA_INTERVAL`), without resetting Puma's max counters. It keeps up
  through TTIN/TTOU, phased restarts, reforks and hot restarts; workers shutting down are flagged and
  not counted as booted; memory (RSS and PSS) is read at most every 15 seconds per
  booted worker.
- `Dash::Puma::QueueTime`: `Server-Timing: queue;dur=<ms>` from `X-Dash-Request-Start` or
  `X-Request-Start`, less Puma's request-body wait; a Railtie inserts it first in Rails apps.
- `dash-puma stats [--json] [--path PATH]` prints a summary of the stats file, or the file itself as
  JSON with `--json`.
