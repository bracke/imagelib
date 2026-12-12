#!/usr/bin/env python3
"""Check that alire.release.toml is alire.toml as Alire publishes it.

The workspace manifest (alire.toml) adds what only a checkout of the sibling
crates needs: path [[pins]] and a [build-profiles] table. Everything else --
metadata, dependencies and their constraints, actions -- must be the same in
the release manifest, and the release manifest must hold no pins. Exits
non-zero, listing every difference, when they drift.
"""
import sys
import tomllib
from pathlib import Path

root = Path(__file__).resolve().parent.parent
work = tomllib.loads((root / "alire.toml").read_text(encoding="utf-8"))
release = tomllib.loads((root / "alire.release.toml").read_text(encoding="utf-8"))
problems = []

if "pins" in release:
    problems.append("alire.release.toml must not pin anything")
for pin in work.get("pins", []):
    for name, spec in pin.items():
        if spec.get("path") != "../" + name:
            problems.append(f"pin {name} is {spec}, not {{ path = \"../{name}\" }}")


def dependencies(manifest):
    found = {}
    for group in manifest.get("depends-on", []):
        found.update(group)
    return found


if dependencies(work) != dependencies(release):
    problems.append(f"dependencies differ: {dependencies(work)} vs {dependencies(release)}")
for name in dependencies(work):
    pinned = any(name in pin for pin in work.get("pins", []))
    if not pinned and name not in ("gnat_native",) and dependencies(work)[name] == "*":
        problems.append(f"{name} is '*' but not pinned: give it a version constraint")

for key in sorted(set(work) | set(release)):
    if key in ("pins", "build-profiles", "depends-on"):
        continue
    if work.get(key) != release.get(key):
        problems.append(f"{key} differs: {work.get(key)!r} vs {release.get(key)!r}")

for problem in problems:
    print("release_check:", problem, file=sys.stderr)
if problems:
    sys.exit(1)
print("imagelib release checks passed")
