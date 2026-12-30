# cofiswarm-observer

Go HTTP sidecar that watches a Cofiswarm swarm: optional bus ingest for a live component roster and alerts, an embedded dashboard, process/Docker stats, and Prometheus metrics scraped from slot-manager.

## What it does

`cofiswarm-observer` is a single binary (`cmd/cofiswarm-observer`) that listens on HTTP (default `:8016`) and:

- Serves an embedded HTML dashboard at `/` that polls the live APIs every 3s (roster, alerts, self CPU/memory, Docker container stats when available).
- Optionally tails the observer bus via [cofiswarm-zmq-bridge](https://github.com/keepdevops/cofiswarm-zmq-bridge) — either ZMQ egress (`COFISWARM_ZMQ_EGRESS_ADDR`) or the bridge SSE stream (`COFISWARM_BRIDGE_URL`). Bus ingest is **off** unless one of those is set.
- Normalizes `*.announce` / `*.goodbye` into `swarm.observer.presence`, tracks alerts from `*.alert`, and (when a bridge HTTP base is configured) republishes presence and periodic `swarm.observer.hello` for crash detection / TTL reaping.
- Persists alerts to a JSON file under the XDG data tree so they survive restarts (roster is in-memory only and rebuilds from announce/hello).
- Exposes Prometheus text at `/metrics` by fetching slot-manager’s `/api/pressure` (default `http://127.0.0.1:8013`).
- Lists `*.yaml` files from its plugins directory at `/v1/plugins` (listing only; see [Status / limitations](#status--limitations)).

## Part of Cofiswarm

This repository is a self-supporting Go module in the larger Cofiswarm application. Author: **Bret Kuhne, Coficube LLC**.

- Product home: [Cofiswarm Desktop](https://keepdevops.github.io/cofiswarm-desktop/)
- Module: `github.com/keepdevops/cofiswarm-observer`

## Requirements

- Go **1.22** or newer (see `go.mod`; verified with Go 1.22.2)
- Linux `/proc` (and optionally cgroup) for `/v1/stats` self metrics
- Optional: a running [zmq-bridge](https://github.com/keepdevops/cofiswarm-zmq-bridge) for bus ingest
- Optional: Docker Engine API (unix socket or `COFISWARM_DOCKER_HOST` proxy) for `/v1/docker`
- Optional: slot-manager reachable for non-empty `/metrics`

## Install / build

```bash
git clone https://github.com/keepdevops/cofiswarm-observer.git
cd cofiswarm-observer
make build
# equivalent: go build -o bin/cofiswarm-observer ./cmd/cofiswarm-observer
```

Verified on this checkout:

```text
$ make build
go build -o bin/cofiswarm-observer ./cmd/cofiswarm-observer

$ make test
go build -o bin/cofiswarm-observer ./cmd/cofiswarm-observer
./test/scripts/assert-layout.sh observer
ok: standalone layout for observer
./test/scripts/test-gate.sh
ok: observer /healthz + /v1/plugins serves the repo's plugins/ (no FHS)

$ go test ./...
ok  github.com/keepdevops/cofiswarm-observer/internal/alertstore
ok  github.com/keepdevops/cofiswarm-observer/internal/bustail
ok  github.com/keepdevops/cofiswarm-observer/internal/metrics
```

A multi-stage `Dockerfile` builds a static binary (`CGO_ENABLED=0`) and runs as a non-root user on Alpine, exposing port 8016. Docker was not available in the environment used to write this README, so the image build was not executed here.

## Usage

```bash
./bin/cofiswarm-observer -listen :8016
```

Flags:

| Flag | Default | Meaning |
|------|---------|---------|
| `-listen` | `:8016` | HTTP listen address |

Without bus env vars, the process only serves HTTP (dashboard + APIs; `/v1/observed` reports `"enabled": false`).

### HTTP endpoints

| Path | Method | Purpose |
|------|--------|---------|
| `/` | GET | Embedded dashboard (`text/html`) |
| `/healthz` | GET | Liveness (`ok`) |
| `/v1/plugins` | GET | JSON list of `*.yaml` paths under the plugins dir |
| `/v1/observed` | GET | `{enabled, online, alerts}` from the bus tailer (empty/`enabled:false` when ingest is off) |
| `/v1/alerts/clear` | POST | Clear in-memory (and persisted) alerts; returns `{cleared}` |
| `/v1/stats` | GET | Observer process self CPU/memory (`{self: …}`) |
| `/v1/docker` | GET | Stats for containers whose name contains `cofiswarm` (`available:false` if the socket/proxy is unreachable) |
| `/metrics` | GET | Prometheus exposition from slot-manager pressure (or a scrape-error comment line) |

Example (commands run against a local binary on `:18016`):

```bash
curl -sS http://127.0.0.1:18016/healthz
# ok

curl -sS http://127.0.0.1:18016/v1/observed
# {"alerts":null,"enabled":false,"online":null}

curl -sS http://127.0.0.1:18016/v1/stats
# {"self":{"cpu_pct":…,"mem_used":…,"mem_total":…,"mem_pct":…}}

curl -sS -X POST http://127.0.0.1:18016/v1/alerts/clear
# {"cleared":0}
```

### Bus ingest

Pick a read path with environment variables (ZMQ wins if both are set):

| Env | Effect |
|-----|--------|
| `COFISWARM_ZMQ_EGRESS_ADDR` | Subscribe to the bridge ZMQ egress PUB (e.g. `tcp://127.0.0.1:5557`). Filter: `COFISWARM_ZMQ_FILTER` (default `swarm.`). |
| `COFISWARM_BRIDGE_URL` | Tail the bridge SSE stream at `{base}/v1/stream`, and republish translated presence/hello to `{base}/v1/publish`. |

With only the ZMQ address set, ingest is read-only: announce→presence translation still updates the local roster, but republish of presence/hello is skipped (logged).

Liveness (hello + TTL reap) runs whenever ingest is enabled:

| Env | Default | Meaning |
|-----|---------|---------|
| `COFISWARM_PRESENCE_TTL` | `45s` | Reap components unseen longer than this; `0` disables liveness |
| `COFISWARM_HELLO_INTERVAL` | `15s` | How often to broadcast `swarm.observer.hello` |

## Configuration

### Paths (XDG)

Resolved by `internal/xdgpath` (no system-wide FHS fallbacks):

| What | Default path |
|------|----------------|
| Plugins dir | `$XDG_DATA_HOME/cofiswarm/observer/plugins` (else `~/.local/share/cofiswarm/observer/plugins`) |
| Alerts file | `$XDG_DATA_HOME/cofiswarm/observer/alerts.json` (else under `~/.local/share/…`) |
| Agent logs dir (logged at startup) | `$XDG_STATE_HOME/cofiswarm/agent_logs` (else `~/.local/state/cofiswarm/agent_logs`) |

Deployments that want a fixed tree point `XDG_CONFIG_HOME` / `XDG_DATA_HOME` / `XDG_STATE_HOME` at it.

### Environment

| Variable | Default | Role |
|----------|---------|------|
| `COFISWARM_BRIDGE_URL` | unset | Bridge HTTP base for SSE ingest + republish |
| `COFISWARM_ZMQ_EGRESS_ADDR` | unset | ZMQ egress subscribe address |
| `COFISWARM_ZMQ_FILTER` | `swarm.` | ZMQ SUB filter prefix |
| `COFISWARM_PRESENCE_TTL` | `45s` | Presence TTL (Go duration) |
| `COFISWARM_HELLO_INTERVAL` | `15s` | Hello broadcast interval |
| `COFISWARM_OBSERVER_ALERTS` | `$XDG_DATA_HOME/…/alerts.json` | Alert persistence path; `off` disables |
| `COFISWARM_OBSERVER_ALERTS_MAX` | `1000` | Max alerts kept on disk |
| `COFISWARM_SLOT_MANAGER_URL` | `http://127.0.0.1:8013` | Base URL for `/api/pressure` used by `/metrics` |
| `COFISWARM_DOCKER_HOST` | unset | HTTP Docker API base (e.g. socket proxy); preferred over the unix socket |
| `COFISWARM_DOCKER_SOCK` | `/var/run/docker.sock` | Unix socket when `COFISWARM_DOCKER_HOST` is unset |

Shipped YAML under `plugins/` (`metrics.yaml`, `rss.yaml`, `sink-agent-logs.yaml`) is what `/v1/plugins` lists when that directory is linked or copied into the plugins path (as `test/scripts/test-gate.sh` does). The Go binary does not parse plugin YAML to load exporters or sinks.

## Status / limitations

- **Plugin YAML is inventory only.** `/v1/plugins` globs `*.yaml`; nothing in this module executes `rss.yaml` or `sink-agent-logs.yaml`. Prometheus `/metrics` is implemented in Go (`internal/metrics`) against slot-manager, not driven by `metrics.yaml`.
- **`logsDir` is unused beyond startup logging.** The agent-logs path is resolved and printed; there is no HTTP handler or file watcher for agent logs in the Go code.
- **Bus ingest is opt-in.** Without `COFISWARM_BRIDGE_URL` / `COFISWARM_ZMQ_EGRESS_ADDR`, `/v1/observed` returns `"enabled": false` and empty roster/alerts.
- **`/metrics` needs slot-manager.** If slot-manager is down, the body is HELP/TYPE headers plus a scrape-error comment (verified when nothing listened on `:8013`).
- **Docker stats fail soft.** Without a reachable Docker API, `/v1/docker` returns `available: false` and an error string; the process keeps serving.
- **`legacy/cpp/`** holds older C++ telemetry / RSS / agent-metrics sources. They are not built or linked by this Go module’s `Makefile` / `go build`.
- **`spec/log-format.md`** documents an agent log line format and an FHS-style `/var/log/cofiswarm/agent_logs/` path that the current Go service does not implement.

## License

Apache License 2.0. See [LICENSE](LICENSE).

Copyright 2026 Bret Kuhne, Coficube LLC.
