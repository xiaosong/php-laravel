#!/usr/bin/env python3
"""Static invariants for the publish workflow. Dependency-free (stdlib only).

The latest-tag rule encodes docker/metadata-action behaviour verified against
upstream src/meta.ts: procRefTag, procSemver, procPep440 and procMatch all pass
latest=true when flavor.latest is 'auto' (the default). So guarding only the
type=raw,value=latest line is not enough -- any other tag type re-adds it.
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORKFLOW = ROOT / ".github" / "workflows" / "docker.yml"

failures = []


def check(name, ok, detail=""):
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  -- {detail}" if detail and not ok else ""))
    if not ok:
        failures.append(name)


lines = WORKFLOW.read_text().splitlines()


def indent(line):
    return len(line) - len(line.lstrip())


def with_block(uses_idx):
    """Collect the `with:` mapping belonging to the step at uses_idx.

    `uses:` and `with:` are sibling keys at the same indent, so the step body
    runs until indentation drops below that of `uses:` (the next `-` entry).
    """
    base = indent(lines[uses_idx])
    body = []
    i = uses_idx + 1
    while i < len(lines):
        line = lines[i]
        if line.strip() and indent(line) < base:
            break
        body.append(line)
        i += 1
    out, capturing, with_pad = [], False, None
    for line in body:
        if re.match(r"\s*with:\s*$", line):
            capturing, with_pad = True, indent(line)
            continue
        if capturing:
            if line.strip() and indent(line) <= with_pad:
                break
            out.append(line)
    return "\n".join(out)


def scalar(block, key):
    m = re.search(rf"^\s*{re.escape(key)}:\s*(.+)$", block, re.M)
    return m.group(1).strip() if m else None


def block_scalar(block, key):
    m = re.search(rf"^\s*{re.escape(key)}:\s*\|\s*\n((?:[ \t]+.*\n?)+)", block, re.M)
    if not m:
        return scalar(block, key) or ""
    body = m.group(1)
    pad = min(indent(l) for l in body.splitlines() if l.strip())
    return "\n".join(l[pad:] for l in body.splitlines())


metadata_steps = []
buildpush_steps = []
for i, line in enumerate(lines):
    m = re.match(r"\s*uses:\s*(\S+)", line)
    if not m:
        continue
    action = m.group(1).split("@")[0]
    if action == "docker/metadata-action":
        metadata_steps.append((i, with_block(i)))
    elif action == "docker/build-push-action":
        buildpush_steps.append((i, with_block(i)))

check("metadata-action steps found", len(metadata_steps) >= 1, "none parsed")
check("build-push-action steps found", len(buildpush_steps) >= 1, "none parsed")

for n, (idx, block) in enumerate(metadata_steps, 1):
    flavor = block_scalar(block, "flavor")
    check(
        f"metadata step {n} disables implicit latest",
        re.search(r"latest\s*=\s*false", flavor) is not None,
        "flavor must set latest=false; upstream tag types add 'latest' implicitly under the default latest=auto",
    )
    tags = block_scalar(block, "tags")
    for tl in tags.splitlines():
        tl = tl.strip()
        if not tl or tl.startswith("#"):
            continue
        if re.search(r"value\s*=\s*latest", tl):
            check(
                f"metadata step {n}: explicit latest is guarded",
                "enable=" in tl,
                f"latest must carry an enable= guard excluding prereleases: {tl}",
            )
            check(
                f"metadata step {n}: latest guard excludes prereleases",
                "contains(github.ref_name, '-')" in tl,
                f"guard must exclude '-' so rc/beta tags never overwrite latest: {tl}",
            )
        elif re.match(r"type\s*=\s*(ref|semver|pep440|match)", tl):
            check(
                f"metadata step {n}: {tl.split(',')[0]} cannot re-add latest",
                re.search(r"latest\s*=\s*false", flavor) is not None,
                "this tag type sets latest implicitly unless flavor latest=false",
            )

# Both metadata steps must agree, or the two registries get different tag sets.
if len(metadata_steps) >= 2:
    a = block_scalar(metadata_steps[0][1], "tags"), block_scalar(metadata_steps[0][1], "flavor")
    b = block_scalar(metadata_steps[1][1], "tags"), block_scalar(metadata_steps[1][1], "flavor")
    check("metadata steps agree on tags/flavor", a == b, "build and merge must resolve identical tags")

for n, (idx, block) in enumerate(buildpush_steps, 1):
    for key in ("cache-from", "cache-to"):
        val = scalar(block, key) or ""
        check(
            f"build-push step {n}: {key} has explicit scope",
            "scope=" in val,
            "without scope= the gha cache is shared across refs and platforms and replays stale layers",
        )

joined = "\n".join(lines)
check(
    "multi-arch manifest is verified after publish",
    "linux/amd64,linux/arm64" in joined and "imagetools inspect" in joined,
    "publish must assert both platforms and matching cross-registry digests",
)
check(
    "cross-registry digest equality asserted",
    "GHCR_TOP_DIGEST" in joined and "DOCKERHUB_TOP_DIGEST" in joined,
    "both registries must be proven to serve the same manifest",
)

print()
if failures:
    print(f"{len(failures)} check(s) failed")
    sys.exit(1)
print("all workflow checks passed")