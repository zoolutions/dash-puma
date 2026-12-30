# dash-puma

Puma reports to [dash](https://github.com/zoolutions/dash). It keeps a JSON stats file current inside the
container, and it sends `Server-Timing: queue;dur=<ms>` on every response that carries a readable request
stamp. There is no listener, no
token and no network path: dash reads the file with one `docker exec <container> cat`.

It depends only on Puma (7 or later) and Rack.

## Install

```ruby
# Gemfile
gem "dash-puma"
```

```ruby
# config/puma.rb
plugin :dash
```

In Rails, the Railtie keeps the queue timer first even if a later initializer inserts middleware
at position zero. To opt out, put `config.middleware.delete Dash::Puma::QueueTime` in your
application configuration.

Other Rack apps add the middleware themselves:

```ruby
# config.ru
require "dash/puma"
use Dash::Puma::QueueTime
```

## The stats file

Puma's master rewrites the file every `DASH_PUMA_INTERVAL` seconds. Each write goes to a temp file in
the same directory and is then renamed into place, so a reader never sees half a file. On start the
master removes the temp files an earlier process left (a hot restart can exec mid-write).

The payload is schema 1. dash reads it, so it is a contract: fields are only added, never renamed or
removed, and a change that breaks a reader bumps `schema`.

```json
{ "schema": 1, "at": "2026-12-12T10:00:02.250Z", "server": "puma", "puma": "8.2.0", "pid": 1,
  "mode": "cluster", "workers_target": 3, "booted_workers": 3, "phase": 0,
  "threads": { "min": 3, "max": 3 },
  "shutdown": { "worker_shutdown_timeout": 30, "force_shutdown_after": null },
  "preload_app": true,
  "workers": [ { "index": 0, "pid": 12, "phase": 0, "booted": true, "shutting_down": false,
                 "last_checkin": "2026-12-12T10:00:00.000Z",
                 "backlog": 0, "running": 3, "pool_capacity": 1, "busy_threads": 2, "max_threads": 3,
                 "requests_count": 1042, "rss_bytes": 512000000, "pss_bytes": 301000000 } ] }
```

| Field | Meaning |
|---|---|
| `at` | When the master wrote the file (UTC, milliseconds) |
| `pid` | The Puma master's PID (1 when Puma is the container's entrypoint) |
| `mode` | `cluster`, or `single` when Puma runs without workers |
| `workers_target` | Puma's `workers` setting, which TTIN and TTOU move (never below 1). `1` in single mode |
| `booted_workers` | Workers that have booted and are not shutting down |
| `phase` | The phased-restart generation |
| `threads` | Puma's `threads min, max` |
| `shutdown.worker_shutdown_timeout` | Seconds Puma waits for a worker to stop before it kills it |
| `shutdown.force_shutdown_after` | Seconds Puma gives in-flight requests on shutdown; `null` when it waits forever |
| `workers[]` | One entry per worker, or one for the single-mode server |
| `workers[].shutting_down` | Puma has sent the worker TERM (after TTOU, or the old phase of a phased restart); it stays in the list until it exits |
| `workers[].last_checkin` | The worker's last check-in with the master. Single mode has no master to check in with: the reporter runs in the server's own process and writes the time of the tick, so read it as "the process is alive", not "the server is serving"; `null` before the server runs |
| `backlog` … `requests_count` | The worker's thread pool at its last check-in; `null` before its first one |
| `rss_bytes`, `pss_bytes` | From `/proc/<pid>/smaps_rollup`. PSS splits shared pages between the processes sharing them, so it is what a copy-on-write worker really costs. Read every tick while a worker boots, then at most every 15 seconds per worker (the kernel walks the whole address space, about 30 ms for a 1.5 GB process). Left out where `/proc` is missing |

A cluster worker checks in every `worker_check_interval` (Puma's default is 5 seconds), so its numbers
are up to that old.

The file keeps up through TTIN and TTOU, a phased restart (USR1), a `fork_worker` refork (URG) and a
hot restart (USR2, which execs the master: the new process starts writing again).

### The `booted` file

Next to the JSON sits a one-line file for shell readers:

```
<booted_workers> <workers_target> <unix_seconds>
```

A container shares the host's clock, so a wait loop on the host judges the file's age against its own
`date +%s`.

Each file is replaced atomically, but not the two as a pair: the booted file follows a moment after
`stats.json`, so a reader can catch one tick in one file and the previous tick in the other. Read
each on its own; do not compare them.

### Puma's counters stay untouched

The gem never calls `Puma.stats`, `Launcher#stats` or `Server#stats`. Each resets Puma's max counters
(`backlog_max`, `reactor_max`), so a poll every two seconds would zero them for every other reader, such
as an APM's Puma plugin. It reads the same numbers through readers that change nothing. Those readers
are Puma internals, and they live in one class, `Dash::Puma::Source`, tested against Puma 7 and 8.

## Environment

| Variable | Default | |
|---|---|---|
| `DASH_PUMA_STATS` | `/tmp/dash-puma/stats.json` | The JSON file |
| `DASH_PUMA_BOOTED` | `booted` next to `DASH_PUMA_STATS` | The one-line file |
| `DASH_PUMA_INTERVAL` | `2` | Seconds between writes, at least `0.1`; any other value warns and keeps 2 |

A write that fails (a read-only filesystem, a full disk) is logged to stderr once and retried on the
next tick. It never stops Puma.

## The queue-time header

dash-proxy stamps every request with `X-Dash-Request-Start: t=<unix ms>`, and it prefers the app's own
`Server-Timing: queue;dur=<ms>` to its own estimate. `Dash::Puma::QueueTime`:

- reads `X-Dash-Request-Start`, falling back to `X-Request-Start` (Heroku, nginx);
- accepts `t=<ms>`, `t=<seconds.fraction>` and a bare number, telling seconds, milliseconds and
  microseconds apart by size;
- subtracts `puma.request_body_wait`, the time Puma spent reading a slow client's body;
- clamps at 0, so a clock that runs ahead never reports a negative wait;
- appends to an existing `Server-Timing` header (`db;dur=3, queue;dur=12.5`) instead of replacing it.

A request without a readable stamp gets no `Server-Timing` entry.

## dash-puma stats

```
$ dash-puma stats
puma 8.2.0 cluster, pid 1, phase 0: 3 of 3 workers booted (written 0.4s ago)
threads 3:3, worker_shutdown_timeout 30s, force_shutdown_after forever, preload_app yes

worker  pid  booted  busy/max  backlog  requests  pss      rss
0       12   yes     2/3       0        1042      287 MiB  488 MiB
...
```

`--json` prints the file as indented JSON, whatever its schema; `--path PATH` reads another file. The
summary reads schema 1 only: a file of another schema exits 1 and names its schema.

## Development

```bash
bundle install
bundle exec rake          # tests + RuboCop
PUMA_VERSION="~> 7.0" bundle update puma && bundle exec rake test   # against Puma 7
```

## License

MIT, see [LICENSE](LICENSE).
