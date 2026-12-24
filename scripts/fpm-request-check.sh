#!/usr/bin/env bash
# Boot php-fpm against the rendered config and assert the access log line that a
# real request produces. This is what `php-fpm -tt` cannot prove: access.format
# macros expand at request time, so a bad %{...}e name passes -tt and logs "-".
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Shared download cache only: the sandbox, log and port must be private per run,
# otherwise concurrent invocations read each other's config and log lines.
CACHE="${FPM_CACHE_DIR:-${TMPDIR:-/tmp}/fpm-config-check}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/fpm-request.XXXXXX")"
SANDBOX="$WORK/sandbox"
ETC="$SANDBOX/etc"
PHP_FPM="${PHP_FPM:-$(command -v php-fpm || echo /opt/homebrew/sbin/php-fpm)}"
PHP_BIN="${PHP_BIN:-$(command -v php)}"
trap 'rm -rf "$WORK"' EXIT

FPM_SANDBOX_DIR="$SANDBOX" bash "$ROOT/scripts/fpm-config-check.sh" >/dev/null

PORT="$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')"
DOCROOT="$WORK/www"
mkdir -p "$DOCROOT"
printf '<?php header("Content-Type: text/plain"); echo "probe-ok\\n";\n' > "$DOCROOT/index.php"

# Local-only overrides: a free port, and a docroot that exists on this machine.
cat > "$ETC/php-fpm.d/zz-probe.conf" <<CONF
[www]
listen = 127.0.0.1:$PORT
CONF

LOG="$WORK/fpm.log"
: > "$LOG"
"$PHP_FPM" -F -R -y "$ETC/php-fpm.conf" >"$LOG" 2>&1 &
FPM_PID=$!
trap 'kill "$FPM_PID" 2>/dev/null || true; wait "$FPM_PID" 2>/dev/null || true; rm -rf "$WORK"' EXIT

for _ in $(seq 1 50); do
  if grep -q "ready to handle connections" "$LOG" 2>/dev/null; then break; fi
  if ! kill -0 "$FPM_PID" 2>/dev/null; then echo "FAIL: php-fpm exited early"; cat "$LOG"; exit 1; fi
  sleep 0.1
done

RESP="$("$PHP_BIN" "$ROOT/scripts/fastcgi-probe.php" "127.0.0.1:$PORT" "$DOCROOT/index.php" 198.51.100.7 2>&1)" || {
  echo "FAIL: probe failed"; echo "$RESP"; cat "$LOG"; exit 1;
}

if ! grep -q "probe-ok" <<<"$RESP"; then
  echo "FAIL: unexpected FastCGI response"; echo "$RESP"; cat "$LOG"; exit 1
fi
echo "PASS  FastCGI request served"

sleep 0.3
ACCESS="$(grep -E '"GET /index.php"' "$LOG" | tail -1 || true)"
if [ -z "$ACCESS" ]; then
  echo "FAIL: no access log line for the request"; cat "$LOG"; exit 1
fi
echo "      $ACCESS"

fail=0
assert_log() {
  if grep -qE "$2" <<<"$ACCESS"; then echo "PASS  $1"; else echo "FAIL  $1  (pattern: $2)"; fail=1; fi
}
# php-fpm takes REMOTE_ADDR from the FastCGI param the proxy sends; it does not
# derive it from the socket peer. 198.51.100.7 is TEST-NET-2, sent by the probe.
assert_log "access log records the proxy-supplied client IP" '^198\.51\.100\.7 '
assert_log "access log records method and URI" '"GET /index\.php"'
assert_log "access log records the response status" '" 200$'

# The image cannot invent a client IP: if the proxy omits REMOTE_ADDR the macro
# expands to "-", which is why a wrong client IP is a proxy-layer problem.
"$PHP_BIN" "$ROOT/scripts/fastcgi-probe.php" "127.0.0.1:$PORT" "$DOCROOT/index.php" >/dev/null 2>&1 || true
sleep 0.3
NOIP="$(grep -E '"GET /index.php"' "$LOG" | tail -1 || true)"
if grep -qE '^- ' <<<"$NOIP"; then
  echo "PASS  omitting REMOTE_ADDR logs '-' (image cannot fix the proxy layer)"
else
  echo "FAIL  expected '-' when the proxy omits REMOTE_ADDR, got: $NOIP"; fail=1
fi

echo
if [ "$fail" != 0 ]; then echo "--- fpm log ---"; cat "$LOG"; exit 1; fi
echo "access.format expands correctly at request time"