#!/usr/bin/env python3
"""Static invariants for the Dockerfile. Dependency-free (stdlib only)."""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOCKERFILE = ROOT / "Dockerfile"
README = ROOT / "README.md"

failures = []


def check(name, ok, detail=""):
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  -- {detail}" if detail and not ok else ""))
    if not ok:
        failures.append(name)


text = DOCKERFILE.read_text()
lines = text.splitlines()

# Stage names are internal aliases, not registry references.
stages = set(re.findall(r"^FROM\s+\S+\s+AS\s+(\S+)", text, re.M | re.I))

external_refs = []
for m in re.finditer(r"^FROM\s+([^\s]+)", text, re.M | re.I):
    if m.group(1) not in stages:
        external_refs.append(m.group(1))
for m in re.finditer(r"COPY\s+--from=([^\s]+)", text):
    if m.group(1) not in stages:
        external_refs.append(m.group(1))

check("external image refs exist", bool(external_refs), "no FROM/COPY --from found")

for ref in external_refs:
    name, _, tag = ref.partition(":")
    check(
        f"pinned to major.minor: {ref}",
        bool(re.match(r"^\d+\.\d+", tag)),
        f"{ref} must carry a major.minor tag (got {tag!r}); floating/bare-major tags drift silently",
    )

check(
    "no :latest anywhere",
    ":latest" not in text,
    "a floating :latest makes rebuilds non-reproducible",
)

# The extension directory name embeds the PHP API number and ZTS suffix, so it
# changes across PHP versions; copying the whole tree survives that.
check(
    "extensions copied as whole tree",
    bool(re.search(r"COPY\s+--from=build\s+/usr/local/lib/php/extensions/\s+/usr/local/lib/php/extensions/", text)),
    "must copy /usr/local/lib/php/extensions/ wholesale",
)
code = "\n".join(l for l in lines if not l.lstrip().startswith("#"))
check(
    "no API-number/ZTS-specific extension path",
    "no-debug" not in code,
    "a no-debug-[non-]zts-<apino> path breaks on every PHP version bump",
)

access = [l for l in lines if "access.format" in l and not l.lstrip().startswith("#")]
check("access.format configured", len(access) == 1, f"expected exactly 1, found {len(access)}")
if access:
    line = access[0]
    check(
        "access.format logs client IP, not socket peer",
        "%{REMOTE_ADDR}e" in line,
        "must use %{REMOTE_ADDR}e; fpm's default %R is the reverse-proxy peer",
    )
    check(
        "access.format does not use %R",
        not re.search(r"%R(?![A-Za-z])", line),
        "%R logs the proxy peer (127.0.0.1 behind FastCGI), not the client",
    )
    check(
        "access.format single-quoted for the shell",
        re.search(r"echo\s+'access\.format", line) is not None,
        'double quotes let the shell eat the \\" escapes',
    )

check(
    "errors go to stderr",
    "php_admin_value[error_log] = /proc/self/fd/2" in text,
    "/var/log is root-owned and the container runs unprivileged",
)
check(
    "display_errors disabled",
    "php_admin_flag[display_errors] = off" in text,
    "errors must not leak into responses",
)

for key in ("user", "group"):
    check(
        f"pool {key} is laravel",
        re.search(rf"s/\s*{key} = www-data/{key} = laravel/", text) is not None
        or re.search(rf"{key} = laravel", text) is not None,
        f"pool {key} must be rewritten to laravel",
    )
check("container runs unprivileged", re.search(r"^USER\s+laravel\s*$", text, re.M) is not None)

check(
    "pm.max_children raised",
    "pm.max_children = 15" in text,
    "default of 5 is too low for the intended workload",
)

# README must not drift from what is actually built.
# Join backslash continuations so multi-line RUN lists parse as one statement.
joined = re.sub(r"\\\s*\n\s*", " ", code)
installed = set()
for m in re.finditer(r"docker-php-ext-install[ \t]+(?:-j\S+[ \t]+)?([a-z0-9_]+(?:[ \t]+[a-z0-9_]+)*)", joined):
    installed.update(m.group(1).split())
installed.update(re.findall(r"pecl\s+install\s+([a-z0-9_]+)", joined))
installed.update(re.findall(r"docker-php-ext-enable\s+([a-z0-9_]+)", joined))

readme = README.read_text().replace("\\_", "_").lower()
missing = sorted(e for e in installed if e not in readme)
check(
    "README lists every built extension",
    not missing,
    f"README is missing: {', '.join(missing)} (built: {', '.join(sorted(installed))})",
)

print()
if failures:
    print(f"{len(failures)} check(s) failed")
    sys.exit(1)
print("all Dockerfile checks passed")