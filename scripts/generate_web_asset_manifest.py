#!/usr/bin/env python3
"""Write the package Web asset inventory from the pinned candidate inputs."""

from __future__ import annotations

import hashlib
import json
import pathlib
import re
import subprocess
import sys
import zipfile


ROOT = pathlib.Path(__file__).resolve().parents[1]
RUNTIME = ROOT / "web/runtime"
LOCK = ROOT / "native/upstream/tinyasr.lock.json"
WORKER = ROOT / "web/workers/tinyasr_worker.js"
WASM = RUNTIME / "tinyasr.wasm"
SOURCE_BUNDLE = RUNTIME / "tinyasr-corresponding-source.zip"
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
    subprocess.run(
        [
            sys.executable,
            str(ROOT / "scripts/package_tinyasr_corresponding_source.py"),
            "--source-dir",
            str(source),
            "--artifact",
            "web/runtime/tinyasr.wasm",
            "--target",
            "web",
            "--output",
            "web/runtime/tinyasr-corresponding-source.zip",
        ],
        cwd=ROOT,
        check=True,
    )
    with zipfile.ZipFile(SOURCE_BUNDLE) as bundle:
        source_manifest = json.loads(bundle.read("source-manifest.json"))
    if source_manifest["artifact"]["sha256"] != sha256(WASM):
        raise SystemExit("corresponding-source bundle does not match the Web runtime")
    rustc_output = subprocess.check_output(["rustc", "-Vv"], text=True)
    rustc_info = {
        key: value
        for line in rustc_output.splitlines()
        if ": " in line
        for key, value in [line.split(": ", 1)]
    }
    if rustc_info.get("release") != "1.98.1":
        raise SystemExit(f"refusing an unpinned Rust toolchain: {rustc_info.get('release')}")
    if rustc_info.get("commit-hash") != "48a229ceaefd4985c50990b14116b6d856af0985":
        raise SystemExit("refusing an unpinned rustc build")
    cargo_version = subprocess.check_output(["cargo", "--version"], text=True).strip()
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
            "rustcCommit": rustc_info["commit-hash"],
            "rustcCommitDate": rustc_info["commit-date"],
            "rustcHost": rustc_info["host"],
            "llvmVersion": rustc_info["LLVM version"],
            "cargoVersion": cargo_version,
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
            "LICENSE",
            "LICENSING.md",
            "THIRD_PARTY_NOTICES.md",
            "LICENSES/GPL-3.0-or-later.txt",
            "LICENSES/MPL-2.0.txt",
            "LICENSES/TinyASR-App-Store-Exception.md",
            "LICENSES/SILERO-VAD-MIT.txt",
            "LICENSES/FLUTTER-BSD-3-CLAUSE.txt",
            "docs/licensing/pub-dependencies.json",
            "web/runtime/NOTICE.md",
            "web/runtime/TINYASR-LICENSE.txt",
            "native/upstream/tinyasr.lock.json",
            "native/upstream/rust-dependencies.json",
            "native/upstream/NOTICE.md",
            "native/upstream/README.md",
            "scripts/apply_upstream_patches.py",
            "scripts/check_upstream_lock.py",
            "scripts/build_web_candidate.sh",
            "scripts/package_tinyasr_corresponding_source.py",
            *[item["path"] for item in patch_inventory],
        ],
        "correspondingSource": {
            "archive": "web/runtime/tinyasr-corresponding-source.zip",
            "sha256": sha256(SOURCE_BUNDLE),
            "sizeBytes": SOURCE_BUNDLE.stat().st_size,
            "upstreamCommit": source_manifest["upstream"]["commit"],
            "cApiVersion": source_manifest["upstream"]["cApiVersion"],
            "patchInventory": source_manifest["upstream"]["patchInventory"],
            "artifactSha256": source_manifest["artifact"]["sha256"],
        },
    }
    (RUNTIME / "assets.json").write_text(
        json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    print(f"wrote {RUNTIME / 'assets.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
