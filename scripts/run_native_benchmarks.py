#!/usr/bin/env python3
"""Run the host-native public-API benchmark against pinned temporary fixtures."""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import shutil
import subprocess


ROOT = pathlib.Path(__file__).resolve().parents[1]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixtures", required=True, type=pathlib.Path)
    parser.add_argument("--output", required=True, type=pathlib.Path)
    parser.add_argument("--samples", default=5, type=int)
    parser.add_argument("--lifecycle-cycles", default=5, type=int)
    parser.add_argument("--model-source", choices=("file", "bytes"), default="file")
    parser.add_argument("--long-recording-repeats", default=0, type=int)
    args = parser.parse_args()
    fixtures = args.fixtures.resolve()
    output = args.output.resolve()
    manifest_path = fixtures / "benchmark-fixture-manifest.json"
    if not manifest_path.is_file():
        parser.error("--fixtures must contain benchmark-fixture-manifest.json")
    manifest = json.loads(manifest_path.read_text())
    if manifest.get("schemaVersion") != 1:
        parser.error("Unsupported benchmark fixture manifest schema.")
    if output.exists():
        parser.error("Refusing to overwrite an existing benchmark report.")
    if not 1 <= args.samples <= 100:
        parser.error("--samples must be between 1 and 100.")
    if not 1 <= args.lifecycle_cycles <= 1000:
        parser.error("--lifecycle-cycles must be between 1 and 1000.")
    if not 0 <= args.long_recording_repeats <= 100:
        parser.error("--long-recording-repeats must be between 0 and 100.")
    flutter = shutil.which("flutter")
    if flutter is None:
        parser.error("Flutter executable not found in PATH.")

    commit = subprocess.check_output(
        ["git", "-C", str(ROOT), "rev-parse", "HEAD"], text=True
    ).strip()
    dirty = subprocess.check_output(
        [
            "git",
            "-C",
            str(ROOT),
            "status",
            "--porcelain",
            "--untracked-files=all",
        ],
        text=True,
    )
    if dirty:
        parser.error(
            "The checkout must be committed and free of tracked/untracked changes "
            "so the report can identify its exact source commit."
        )
    environment = os.environ.copy()
    environment.update(
        {
            "TINYASR_RUN_BENCHMARK": "1",
            "TINYASR_SMOKE_DIR": str(fixtures),
            "TINYASR_BENCHMARK_OUTPUT": str(output),
            "TINYASR_BENCHMARK_SAMPLES": str(args.samples),
            "TINYASR_BENCHMARK_LIFECYCLE_CYCLES": str(args.lifecycle_cycles),
            "TINYASR_BENCHMARK_MODEL_SOURCE": args.model_source,
            "TINYASR_BENCHMARK_LONG_RECORDING_REPEATS": str(
                args.long_recording_repeats
            ),
            "TINYASR_BENCHMARK_SDK_COMMIT": commit,
        }
    )
    command = [
        flutter,
        "test",
        "--no-pub",
        "test/benchmark_harness_test.dart",
        "--reporter",
        "expanded",
    ]
    # Flutter is a .bat shim on Windows; CreateProcess cannot execute it
    # directly. Resolve it first, then let cmd.exe dispatch that shim there.
    result = subprocess.run(
        command,
        cwd=ROOT / "example",
        env=environment,
        shell=os.name == "nt",
    )
    if result.returncode != 0:
        return result.returncode
    if not output.is_file():
        raise RuntimeError("The benchmark runner did not produce its report.")
    report = json.loads(output.read_text())
    if report.get("schemaVersion") != 2:
        raise RuntimeError("The benchmark report schema check failed.")
    print(f"Validated benchmark report schema version 2: {output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
