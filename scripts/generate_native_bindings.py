#!/usr/bin/env python3
"""Generate private FFI bindings from the exact pinned upstream headers."""

from __future__ import annotations

import argparse
import pathlib
import shutil
import subprocess
import sys


ROOT = pathlib.Path(__file__).resolve().parents[1]
HEADER_NAMES = ("tinyasr.h", "tinylid.h")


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

    stage = ROOT / "native/upstream/include"
    stage.mkdir(parents=True, exist_ok=False)
    staged_headers = [stage / name for name in HEADER_NAMES]
    try:
        for name, destination in zip(HEADER_NAMES, staged_headers):
            shutil.copyfile(source / "include" / name, destination)
        subprocess.run(
            ["dart", "run", "ffigen", "--config", "ffigen.yaml"],
            cwd=ROOT,
            check=True,
        )
    finally:
        for header in staged_headers:
            header.unlink(missing_ok=True)
        stage.rmdir()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
