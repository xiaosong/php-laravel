#!/usr/bin/env python3
"""Keep AGENTS.md small and free of facts the executable checks already own.

The ablation eval found 6 of 7 checkable prose claims were stale, and that the
full prose set (10530 B) and the topology-only set (798 B) both failed the
pre-registered prune rule against the 496 B minimal root. This lint makes that
decision stick: prose may index the checks, not restate their values.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
DOC = ROOT / "AGENTS.md"
BUDGET = 700

# Values asserted by check_dockerfile.py / check_workflow.py / the fpm probes.
# Restating them here is how they went stale last time.
OWNED = [
    (r"\bpm\.(max_children|max_spare_servers)\b", "pool sizing is asserted by the fpm config check"),
    (r"\b\d+\.\d+\b", "version pins are asserted by check_dockerfile.py"),
    (r"%\{?[A-Za-z_]+\}?[eR]\b", "access-log macros are asserted by the fpm probes"),
    (r"\b(?:REMOTE_ADDR|X-Forwarded-For|XFF)\b", "client-IP source is asserted by the request probe"),
    (r"\b(?:9000|1000)\b", "listen address and uid/gid are asserted by check_dockerfile.py"),
    (r"\bAsia/Shanghai\b", "timezone is asserted by check_dockerfile.py"),
    (r"\blatest\b", "tag behaviour is asserted by check_workflow.py and the tags CI job"),
]

fails = []


def check(ok, label):
    print(("PASS  " if ok else "FAIL  ") + label)
    if not ok:
        fails.append(label)


text = DOC.read_text() if DOC.exists() else ""
check(DOC.exists(), "AGENTS.md exists")
check(len(text.encode()) <= BUDGET, f"AGENTS.md is within {BUDGET} B (actual {len(text.encode())})")

named = set(re.findall(r"(?:scripts/[\w.\-]+|\.github/workflows/[\w.\-]+)", text))
check(bool(named), "AGENTS.md names at least one executable check")
for rel in sorted(named):
    check((ROOT / rel).exists(), f"named check exists: {rel}")

code = "\n".join(l for l in text.splitlines() if not l.lstrip().startswith("#"))
for pattern, why in OWNED:
    hits = re.findall(pattern, code)
    check(not hits, f"does not restate {why}" + (f" (found {hits[:3]})" if hits else ""))

print()
if fails:
    sys.exit(f"{len(fails)} instruction check(s) failed")
print("all instruction checks passed")