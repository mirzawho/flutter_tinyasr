#!/usr/bin/env python3
"""Validate the upstream lock, then apply its ordered local patch inventory."""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import subprocess
import sys


ROOT = pathlib.Path(__file__).resolve().parents[1]
LOCK = ROOT / "native/upstream/tinyasr.lock.json"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-dir", required=True, type=pathlib.Path)
    parser.add_argument(
        "--reverse",
        action="store_true",
        help="reverse the recorded patch inventory in reverse application order",
    )
    args = parser.parse_args()
    source = args.source_dir.resolve()

    check_command = [
        sys.executable,
        str(ROOT / "scripts/check_upstream_lock.py"),
        "--source-dir",
        str(source),
    ]
    if not args.reverse:
        subprocess.run(check_command, cwd=ROOT, check=True)
    lock = json.loads(LOCK.read_text(encoding="utf-8"))
    entries = list(lock["localPatches"])
    if args.reverse:
        entries.reverse()
    changed: list[dict[str, str]] = []
    try:
        for entry in entries:
            patch = (ROOT / entry["path"]).resolve()
            patch_sha256 = hashlib.sha256(patch.read_bytes()).hexdigest()
            if patch_sha256 != entry["sha256"]:
                raise SystemExit(f"Patch checksum mismatch: {entry['path']}")
            command = ["git", "-C", str(source), "apply"]
            if args.reverse:
                command.append("--reverse")
            subprocess.run([*command, "--check", str(patch)], check=True)
            subprocess.run([*command, str(patch)], check=True)
            changed.append(entry)
            action = "Reversed" if args.reverse else "Applied"
            print(f"{action} {entry['path']} ({entry['sha256']})")
    except BaseException:
        rollback = list(reversed(changed))
        for entry in rollback:
            patch = (ROOT / entry["path"]).resolve()
            command = ["git", "-C", str(source), "apply"]
            if not args.reverse:
                command.append("--reverse")
            subprocess.run([*command, str(patch)], check=True)
        raise
    if args.reverse:
        subprocess.run(check_command, cwd=ROOT, check=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
