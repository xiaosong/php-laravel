#!/usr/bin/env bash
# Validate the Dockerfile's php-fpm pool configuration without a container runtime.
#
# Renders the upstream fpm config templates plus the base image's docker.conf,
# then executes the pool-config RUN block *extracted from the Dockerfile itself*
# so shell-quoting mistakes fail here rather than in a published image.
#
# This is a local smoke test. The authoritative check runs inside the built image
# (see .github/workflows/checks.yml); the local php-fpm may be a different minor.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CACHE="${FPM_CACHE_DIR:-${TMPDIR:-/tmp}/fpm-config-check}"
# Downloads are shared; the rendered sandbox must not be, or concurrent runs
# overwrite each other's config. A caller that owns the sandbox passes it in.
if [ -n "${FPM_SANDBOX_DIR:-}" ]; then
  SANDBOX="$FPM_SANDBOX_DIR"
else
  SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/fpm-sandbox.XXXXXX")"
  trap 'rm -rf "$SANDBOX"' EXIT
fi
ETC="$SANDBOX/etc"
PHP_FPM="${PHP_FPM:-$(command -v php-fpm || echo /opt/homebrew/sbin/php-fpm)}"
PHP_SRC_REF="${PHP_SRC_REF:-PHP-8.5}"
BASE_VARIANT="${BASE_VARIANT:-8.5/alpine3.24}"

mkdir -p "$CACHE" "$ETC/php-fpm.d"

fetch() { # fetch <url> <dest>
  [ -s "$2" ] && return 0
  curl -fsSL --max-time 60 "$1" -o "$2.$$.tmp"
  mv -f "$2.$$.tmp" "$2"
}

fetch "https://raw.githubusercontent.com/php/php-src/$PHP_SRC_REF/sapi/fpm/www.conf.in" "$CACHE/www.conf.in"
fetch "https://raw.githubusercontent.com/php/php-src/$PHP_SRC_REF/sapi/fpm/php-fpm.conf.in" "$CACHE/php-fpm.conf.in"
fetch "https://raw.githubusercontent.com/docker-library/php/master/$BASE_VARIANT/fpm/Dockerfile" "$CACHE/base-Dockerfile"

# Render php-fpm.conf
sed -e "s|@php_fpm_sysconfdir@|$ETC|g" \
    -e "s|@prefix@|$SANDBOX|g" \
    "$CACHE/php-fpm.conf.in" > "$ETC/php-fpm.conf"

# Render www.conf exactly as the base image does: www.conf.default -> www.conf,
# with the localhost-only listen address commented out.
sed -e "s|@php_fpm_user@|www-data|g" \
    -e "s|@php_fpm_group@|www-data|g" \
    -e "s|@php_fpm_prefix@|$SANDBOX|g" \
    -e "s|@prefix@|$SANDBOX|g" \
    -e 's|^\(listen = 127.0.0.1:9000\)|;\1|' \
    "$CACHE/www.conf.in" > "$ETC/php-fpm.d/www.conf"

# Reproduce the base image's docker.conf and zz-docker.conf verbatim.
python3 - "$CACHE/base-Dockerfile" "$ETC/php-fpm.d" <<'PY'
import re, sys
src, outdir = sys.argv[1], sys.argv[2]
text = open(src).read()
for name in ("docker.conf", "zz-docker.conf"):
    m = re.search(r"\{\s*((?:[^\n]*\n)*?)\s*\}\s*\|\s*tee\s+php-fpm\.d/" + re.escape(name), text)
    if not m:
        sys.exit(f"could not locate {name} generation in base image Dockerfile")
    body = m.group(1).replace("\\\n", "\n")
    lines = []
    # Several echo statements can share one source line; bare `echo` emits "".
    for em in re.finditer(r"echo\s*(?:'([^']*)'|\"([^\"]*)\")?", body):
        lines.append(em.group(1) if em.group(1) is not None
                     else em.group(2) if em.group(2) is not None else "")
    open(f"{outdir}/{name}", "w").write(
        ("\n".join(lines) + "\n").replace("/proc/self/fd/2", "/dev/stderr"))
PY

# Extract the pool-config RUN block from the Dockerfile and retarget it at the
# sandbox. Local-only substitutions that do not affect config parsing:
#   /proc/self/fd/2 -> /dev/stderr  (macOS has no /proc)
#   BSD sed needs -i ''            (Alpine's GNU sed does not)
RUN_BLOCK="$(python3 - "$ROOT/Dockerfile" "$ETC" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
etc = sys.argv[2]
lines = text.splitlines()
start = next(i for i, l in enumerate(lines)
             if l.startswith("RUN ") and "pm.max_children" in l)
block = [lines[start][len("RUN "):]]
while block[-1].rstrip().endswith("\\"):
    block[-1] = block[-1].rstrip()[:-1]
    start += 1
    block.append(lines[start])
cmd = "\n".join(block)
cmd = cmd.replace("/usr/local/etc", etc)
cmd = cmd.replace("/proc/self/fd/2", "/dev/stderr")
print(cmd)
PY
)"

sed() { # GNU-style `sed -i EXPR FILE` shim for BSD sed
  if [ "${1:-}" = "-i" ]; then shift; command sed -i '' "$@"; else command sed "$@"; fi
}

echo "=== executing Dockerfile pool-config RUN block ==="
eval "$RUN_BLOCK"
unset -f sed

# Local-only: the laravel user does not exist outside the image, and php-fpm
# resolves the pool uid during config post-processing even when not root.
command sed -i '' -e "s/^user = .*/user = $(id -un)/" \
                  -e "s/^group = .*/group = $(id -gn)/" "$ETC/php-fpm.d/www.conf"

echo "=== php-fpm -tt (config test + dump) ==="
DUMP="$("$PHP_FPM" -tt -R -y "$ETC/php-fpm.conf" 2>&1)" || {
  echo "$DUMP"; echo "FAIL: php-fpm rejected the configuration"; exit 1;
}

fail=0
assert_dump() { # assert_dump <label> <pattern>
  if grep -qE "$2" <<<"$DUMP"; then
    echo "PASS  $1"
  else
    echo "FAIL  $1  (pattern: $2)"; fail=1
  fi
}

assert_dump "access.format logs client IP not socket peer" 'access\.format.*%\{REMOTE_ADDR\}e'
assert_dump "access.format keeps literal quotes around request" 'access\.format.*"%m %r"'
assert_dump "pm.max_children raised to 15" 'pm\.max_children.*15'
assert_dump "pm.max_spare_servers raised to 6" 'pm\.max_spare_servers.*6'
assert_dump "errors routed to stderr" 'error_log.*(stderr|fd/2)'

echo
if [ "$fail" != 0 ]; then
  echo "--- relevant effective config ---"
  grep -iE "access\.|error_log|pm\.max_children|pm\.max_spare|user =|group =" <<<"$DUMP" || true
  exit 1
fi
echo "php-fpm configuration is valid and carries the intended pool settings"