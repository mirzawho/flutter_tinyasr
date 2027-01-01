#!/usr/bin/env python3
"""Run the host-native public-API benchmark against pinned temporary fixtures."""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import shutil
import subprocess
import platform
from datetime import datetime, timezone


ROOT = pathlib.Path(__file__).resolve().parents[1]



def cgroup_snapshot() -> dict[str, str | None]:
    """Capture available cgroup v2 limits/counters without host identifiers."""
    paths = {
        "cpuMax": "/sys/fs/cgroup/cpu.max",
        "cpuStat": "/sys/fs/cgroup/cpu.stat",
        "memoryMax": "/sys/fs/cgroup/memory.max",
        "memoryCurrent": "/sys/fs/cgroup/memory.current",
        "memoryPeak": "/sys/fs/cgroup/memory.peak",
        "memoryEvents": "/sys/fs/cgroup/memory.events",
        "cpuPressure": "/sys/fs/cgroup/cpu.pressure",
        "memoryPressure": "/sys/fs/cgroup/memory.pressure",
    }
    result = {}
    for key, name in paths.items():
        try:
            result[key] = pathlib.Path(name).read_text().strip()
        except OSError:
            result[key] = None
    return result


def write_failed_report(
    output: pathlib.Path,
    *,
    commit: str,
    manifest: dict,
    args: argparse.Namespace,
    exit_code: int,
) -> None:
    artifacts = manifest.get("model", {}).get("artifacts", {})
    payload = {
        "schemaVersion": 2,
        "status": "failed",
        "measuredAt": datetime.now(timezone.utc).isoformat(),
        "failure": {
            "category": "benchmark_process_failed",
            "processExitCode": exit_code,
            "stderrOrException": None,
        },
        "configuration": {
            "sampleCount": args.samples,
            "lifecycleCycles": args.lifecycle_cycles,
            "modelLoadMode": args.model_source,
            "longRecordingRepeats": args.long_recording_repeats,
            "livePcmChunkBytes": args.live_chunk_bytes,
            "livePcmCadenceRequestedMicros": args.live_interval_ms * 1000,
            "livePcmCadenceSource": "configured delay awaited after each PCM yield",
        },
        "provenance": {
            "sdkCommit": commit,
            "runtimeRepository": manifest.get("runtime", {}).get("repository"),
            "runtimeRevision": manifest.get("runtime", {}).get("revision"),
            "runtimeApiVersion": manifest.get("runtime", {}).get("apiVersion"),
            "audioFixtureSha256": manifest.get("audio", {}).get("sha256"),
            "modelArtifactSha256": {
                key: value.get("installedSha256")
                for key, value in artifacts.items()
                if isinstance(value, dict)
            },
        },
        "environment": {
            "platform": platform.system(),
            "architecture": platform.machine(),
            "pythonVersion": platform.python_version(),
            "cgroup": cgroup_snapshot(),
        },
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixtures", required=True, type=pathlib.Path)
    parser.add_argument("--output", required=True, type=pathlib.Path)
    parser.add_argument("--samples", default=5, type=int)
    parser.add_argument("--lifecycle-cycles", default=5, type=int)
    parser.add_argument("--model-source", choices=("file", "bytes"), default="file")
    parser.add_argument("--long-recording-repeats", default=0, type=int)
    parser.add_argument("--live-chunk-bytes", default=640, type=int)
    parser.add_argument("--live-interval-ms", default=20, type=int)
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
    if not 1 <= args.live_chunk_bytes <= 131072:
        parser.error("--live-chunk-bytes must be between 1 and 131072.")
    if not 0 <= args.live_interval_ms <= 60000:
        parser.error("--live-interval-ms must be between 0 and 60000.")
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
            "TINYASR_BENCHMARK_LIVE_CHUNK_BYTES": str(args.live_chunk_bytes),
            "TINYASR_BENCHMARK_LIVE_INTERVAL_MS": str(args.live_interval_ms),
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
        write_failed_report(
            output,
            commit=commit,
            manifest=manifest,
            args=args,
            exit_code=result.returncode,
        )
        print(f"Wrote bounded failure context: {output}")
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
