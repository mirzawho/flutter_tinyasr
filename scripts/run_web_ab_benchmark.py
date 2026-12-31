#!/usr/bin/env python3
"""Run sequential same-runner clean-browser baseline/candidate comparisons."""

from __future__ import annotations

import argparse
import json
import pathlib
import subprocess
import tempfile


ROOT = pathlib.Path(__file__).resolve().parents[1]


def run(command: list[str], *, cwd: pathlib.Path = ROOT) -> None:
    print("+ " + " ".join(command), flush=True)
    subprocess.run(command, cwd=cwd, check=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True, help="baseline commit already present in this repository")
    parser.add_argument("--fixture-dir", type=pathlib.Path, required=True)
    parser.add_argument("--output-dir", type=pathlib.Path, required=True)
    args = parser.parse_args()

    baseline = args.base.strip()
    if not baseline or any(c.isspace() for c in baseline):
        parser.error("--base must be one commit identifier")
    # Earlier CI validation scripts may import sibling helpers and leave Python
    # bytecode under this ignored-as-runtime-output directory. Remove only those
    # generated .pyc files so the clean-checkout guard sees source changes only.
    bytecode = ROOT / "scripts" / "__pycache__"
    if bytecode.is_dir():
        for path in bytecode.glob("*.pyc"):
            path.unlink()
        if not any(bytecode.iterdir()):
            bytecode.rmdir()

    candidate = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    status = subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT, text=True).strip()
    if status:
        parser.error("A/B benchmarks require a clean candidate checkout")
    try:
        verified_base = subprocess.check_output(
            ["git", "rev-parse", f"{baseline}^{{commit}}"], cwd=ROOT, text=True
        ).strip()
    except subprocess.CalledProcessError:
        run(["git", "fetch", "--no-tags", "--depth=1", "origin", baseline])
        verified_base = subprocess.check_output(
            ["git", "rev-parse", f"{baseline}^{{commit}}"], cwd=ROOT, text=True
        ).strip()
    if verified_base != baseline:
        parser.error("--base must be a full canonical commit identifier")

    output = args.output_dir.resolve()
    output.mkdir(parents=True, exist_ok=True)
    base_report = output / "baseline.json"
    candidate_report = output / "candidate.json"
    combined_report = output / "comparison.json"
    for path in (base_report, candidate_report, combined_report):
        if path.exists():
            raise FileExistsError(f"refusing to overwrite {path}")

    with tempfile.TemporaryDirectory(prefix="tinyasr_web_baseline_") as temporary:
        baseline_worktree = pathlib.Path(temporary) / "baseline"
        run(["git", "worktree", "add", "--detach", str(baseline_worktree), baseline])
        try:
            run(["python3", "scripts/test_clean_web_consumer.py", "--fixture-dir", str(args.fixture_dir.resolve()), "--benchmark-output", str(base_report)], cwd=baseline_worktree)
        finally:
            run(["git", "worktree", "remove", "--force", str(baseline_worktree)])
    run(["python3", "scripts/test_clean_web_consumer.py", "--fixture-dir", str(args.fixture_dir.resolve()), "--benchmark-output", str(candidate_report)])

    base_data = json.loads(base_report.read_text(encoding="utf-8"))
    candidate_data = json.loads(candidate_report.read_text(encoding="utf-8"))
    if base_data.get("sdkCommit") != baseline or candidate_data.get("sdkCommit") != candidate:
        raise RuntimeError("browser reports do not match the requested source revisions")
    if base_data.get("host") != candidate_data.get("host"):
        raise RuntimeError("baseline and candidate host metadata differ")
    if [item.get("backend") for item in base_data.get("runs", [])] != [item.get("backend") for item in candidate_data.get("runs", [])]:
        raise RuntimeError("baseline and candidate browser backend sets differ")

    combined_report.write_text(
        json.dumps({
            "schemaVersion": 1,
            "method": "sequential baseline then candidate on one clean GitHub-hosted runner",
            "baseline": base_report.name,
            "candidate": candidate_report.name,
            "host": base_data["host"],
            "baselineSdkCommit": baseline,
            "candidateSdkCommit": candidate,
        }, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(f"Web A/B evidence written to {output}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
