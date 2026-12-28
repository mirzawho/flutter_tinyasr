#!/usr/bin/env python3
"""Write the package Web asset inventory from the pinned candidate inputs."""

from __future__ import annotations

import hashlib
import json
import pathlib
import re
import subprocess
import sys


ROOT = pathlib.Path(__file__).resolve().parents[1]
RUNTIME = ROOT / "web/runtime"
LOCK = ROOT / "native/upstream/tinyasr.lock.json"
WORKER = ROOT / "web/workers/tinyasr_worker.js"
WASM = RUNTIME / "tinyasr.wasm"
BUILD_RECIPE = ROOT / "scripts/build_web_candidate.sh"
EXPECTED_COMMIT = "39021c5372df3d311c9968583c60331e03ab097b"


def sha256(path: pathlib.Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main() -> int:
    if len(sys.argv) != 2:
        raise SystemExit("usage: generate_web_asset_manifest.py <fresh-pinned-checkout>")
    source = pathlib.Path(sys.argv[1]).resolve()
    head = subprocess.check_output(
        ["git", "-C", str(source), "rev-parse", "HEAD"], text=True
    ).strip()
    lock = json.loads(LOCK.read_text(encoding="utf-8"))
    if head != EXPECTED_COMMIT or lock["commit"] != head:
        raise SystemExit(f"refusing Web assets from unpinned TinyASR revision: {head}")
    if not WASM.is_file() or not WORKER.is_file():
        raise SystemExit("worker or Wasm candidate is missing")

    worker_text = WORKER.read_text(encoding="utf-8")
    match = re.search(r"const WORKER_BUILD_ID = '([^']+)';", worker_text)
    if match is None:
        raise SystemExit("worker build identity constant was not found")
    normalized_worker = re.sub(
        r"const WORKER_BUILD_ID = '[^']+';",
        "const WORKER_BUILD_ID = 'tinyasr-worker-source';",
        worker_text,
        count=1,
    )
    worker_build_id = "tinyasr-worker-" + hashlib.sha256(
        normalized_worker.encode("utf-8")
    ).hexdigest()[:16]
    worker_text = worker_text[: match.start(1)] + worker_build_id + worker_text[match.end(1) :]
    WORKER.write_text(worker_text, encoding="utf-8")
    patch_inventory = [
        {"path": item["path"], "sha256": item["sha256"]}
        for item in lock["localPatches"]
    ]
    wasm_asset = "packages/flutter_tinyasr/web/runtime/tinyasr.wasm"
    worker_asset = "packages/flutter_tinyasr/web/workers/tinyasr_worker.js"
    manifest = {
        "schemaVersion": 1,
        "workerBuildId": worker_build_id,
        "protocolVersion": 1,
        "apiVersion": lock["runtime"]["cApiVersion"],
        "upstream": {
            "repository": lock["repository"],
            "commit": head,
            "apiVersion": lock["runtime"]["cApiVersion"],
            "sourceLock": "native/upstream/tinyasr.lock.json",
            "sourceChecksums": [
                {
                    "path": item["path"],
                    "gitBlobSha1": item["gitBlobSha1"],
                    "sha256": item["sha256"],
                }
                for item in lock["sourceFiles"]
            ],
            "patchInventory": patch_inventory,
        },
        "build": {
            "target": "wasm32-unknown-unknown",
            "profile": "release",
            "toolchain": "rustc/cargo 1.98.1",
            "recipe": "scripts/build_web_candidate.sh",
            "recipeSha256": sha256(BUILD_RECIPE),
            "rustflags": "-C target-feature=+simd128 with source-path remapping",
        },
        "worker": {
            "packageAsset": worker_asset,
            "urlPath": f"assets/{worker_asset}",
            "buildId": worker_build_id,
            "protocolVersion": 1,
            "apiVersion": lock["runtime"]["cApiVersion"],
            "sha256": sha256(WORKER),
            "sizeBytes": WORKER.stat().st_size,
        },
        "wasm": {
            "packageAsset": wasm_asset,
            "urlPath": f"assets/{wasm_asset}",
            "contentType": "application/wasm",
            "sha256": sha256(WASM),
            "sizeBytes": WASM.stat().st_size,
        },
        "notices": [
            "web/runtime/NOTICE.md",
            "web/runtime/TINYASR-LICENSE.txt",
            "native/upstream/tinyasr.lock.json",
            *[item["path"] for item in patch_inventory],
        ],
    }
    (RUNTIME / "assets.json").write_text(
        json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    print(f"wrote {RUNTIME / 'assets.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
