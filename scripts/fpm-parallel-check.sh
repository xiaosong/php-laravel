#!/usr/bin/env bash
# Regression test: concurrent invocations must not share a sandbox, log or port.
# Five replicates of the ablation eval hit this independently (corrupted log
# lines, stale config, bind collisions) when the sandbox lived in the shared
# download cache.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHARED="$(mktemp -d "${TMPDIR:-/tmp}/fpm-parallel.XXXXXX")"
trap 'rm -rf "$SHARED"' EXIT

N="${FPM_PARALLEL_N:-3}"
pids=()
for i in $(seq 1 "$N"); do
  FPM_CACHE_DIR="$SHARED/cache" bash "$ROOT/scripts/fpm-request-check.sh" \
    >"$SHARED/$i.out" 2>&1 &
  pids+=($!)
done

fail=0
for i in $(seq 1 "$N"); do
  if wait "${pids[$((i - 1))]}"; then
    echo "PASS  concurrent run $i"
  else
    echo "FAIL  concurrent run $i"; cat "$SHARED/$i.out"; fail=1
  fi
done

[ "$fail" = 0 ] || exit 1
echo "$N concurrent request checks passed against one shared download cache"