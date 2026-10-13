#!/usr/bin/env bash
# Functional gate: the observer boots, serves /healthz, and lists this repo's plugins.
# Everything comes from the repo: the plugins are the repo's own plugins/, and config,
# state and logs go to a temp XDG tree, so the gate needs no FHS tree and never writes
# to the real ~/.local/share/cofiswarm (alert persistence lands there by default).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BIN="${ROOT}/bin/cofiswarm-observer"
PORT="${OBSERVER_TEST_PORT:-18016}"

fail() { echo "fail: $*" >&2; exit 1; }
[[ -x "$BIN" ]] || fail "missing ${BIN} (run make build)"
[[ -d "${ROOT}/plugins" ]] || fail "missing ${ROOT}/plugins"

TMP="$(mktemp -d)"
PID=""
cleanup() { [[ -n "$PID" ]] && kill "$PID" 2>/dev/null; wait 2>/dev/null || true; rm -rf "${TMP:?}"; }
trap cleanup EXIT

export XDG_CONFIG_HOME="${TMP}/config" XDG_DATA_HOME="${TMP}/share" XDG_STATE_HOME="${TMP}/state"
# Keep the observer off the live bus.
unset COFISWARM_BRIDGE_URL COFISWARM_ZMQ_EGRESS_ADDR COFISWARM_OBSERVER_ALERTS
# The observer reads plugins from $XDG_DATA_HOME/cofiswarm/observer/plugins; point that
# at the repo's plugins/ so the gate exercises exactly what the repo ships.
mkdir -p "${XDG_DATA_HOME}/cofiswarm/observer"
ln -s "${ROOT}/plugins" "${XDG_DATA_HOME}/cofiswarm/observer/plugins"

"$BIN" -listen ":${PORT}" &
PID=$!
for _ in $(seq 50); do curl -sf "http://127.0.0.1:${PORT}/healthz" >/dev/null 2>&1 && break; sleep 0.1; done

curl -sf "http://127.0.0.1:${PORT}/healthz" >/dev/null || fail "/healthz not ok on :${PORT}"
curl -sf "http://127.0.0.1:${PORT}/v1/plugins" > "${TMP}/plugins.json" || fail "/v1/plugins request failed"
python3 - "${TMP}/plugins.json" "${ROOT}/plugins" <<'EOF' || fail "/v1/plugins does not match the repo's plugins/"
import glob, json, os, sys
got = sorted(os.path.basename(p) for p in json.load(open(sys.argv[1]))["plugins"])
want = sorted(os.path.basename(p) for p in glob.glob(os.path.join(sys.argv[2], "*.yaml")))
assert want, "repo plugins/ has no *.yaml"
assert got == want, f"got {got}, want {want}"
EOF
echo "ok: observer /healthz + /v1/plugins serves the repo's plugins/ (no FHS)"
