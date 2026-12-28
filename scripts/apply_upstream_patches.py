#!/usr/bin/env python3
"""Validate the upstream lock, then apply its ordered local patch inventory."""

from __future__ import annotations

import argparse
import json
import pathlib
import subprocess
import sys


ROOT = pathlib.Path(__file__).resolve().parents[1]
LOCK = ROOT / "native/upstream/tinyasr.lock.json"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-dir", required=True, type=pathlib.Path)
    args = parser.parse_args()
    source = args.source_dir.resolve()

    subprocess.run(
        [
            sys.executable,
            str(ROOT / "scripts/check_upstream_lock.py"),
            "--source-dir",
            str(source),
        ],
        cwd=ROOT,
        check=True,
    )
    lock = json.loads(LOCK.read_text(encoding="utf-8"))
    for entry in lock["localPatches"]:
        patch = (ROOT / entry["path"]).resolve()
        subprocess.run(
            ["git", "-C", str(source), "apply", "--check", str(patch)],
            check=True,
        )
        subprocess.run(
            ["git", "-C", str(source), "apply", str(patch)],
            check=True,
        )
        print(f"Applied {entry['path']} ({entry['sha256']})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
