#!/usr/bin/env python3
"""Validate the Web package inventory, pinned inputs and asset checksums."""

from __future__ import annotations

import hashlib
import json
import pathlib
import re
import sys


ROOT = pathlib.Path(__file__).resolve().parents[1]
RUNTIME = ROOT / "web/runtime"
LOCK_PATH = ROOT / "native/upstream/tinyasr.lock.json"
EXPECTED_COMMIT = "39021c5372df3d311c9968583c60331e03ab097b"
EXPECTED_ASSETS = {
    "web/runtime/assets.json",
    "web/runtime/tinyasr.wasm",
    "web/runtime/TINYASR-LICENSE.txt",
    "web/runtime/NOTICE.md",
    "web/workers/tinyasr_worker.js",
}


def sha256(path: pathlib.Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def main() -> int:
    try:
        lock = json.loads(LOCK_PATH.read_text(encoding="utf-8"))
        manifest_path = RUNTIME / "assets.json"
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        worker_path = ROOT / "web/workers/tinyasr_worker.js"
        wasm_path = RUNTIME / "tinyasr.wasm"
        worker_text = worker_path.read_text(encoding="utf-8")
        build_recipe = ROOT / "scripts/build_web_candidate.sh"

        require(lock["commit"] == EXPECTED_COMMIT, "upstream lock commit changed")
        require(lock["runtime"]["cApiVersion"] == 10, "pinned C API is not version 10")
        require(manifest["schemaVersion"] == 1, "unsupported Web asset manifest schema")
        require(manifest["upstream"]["commit"] == EXPECTED_COMMIT, "manifest upstream commit mismatch")
        require(manifest["apiVersion"] == lock["runtime"]["cApiVersion"], "manifest API mismatch")
        require(manifest["upstream"]["sourceLock"] == "native/upstream/tinyasr.lock.json", "source lock path mismatch")
        require(manifest["upstream"]["sourceChecksums"] == [
            {
                "path": item["path"],
                "gitBlobSha1": item["gitBlobSha1"],
                "sha256": item["sha256"],
            }
            for item in lock["sourceFiles"]
        ], "manifest source checksum inventory differs from the upstream lock")
        require(manifest["upstream"]["patchInventory"] == [
            {"path": item["path"], "sha256": item["sha256"]}
            for item in lock["localPatches"]
        ], "manifest patch inventory differs from the upstream lock")

        worker = manifest["worker"]
        wasm = manifest["wasm"]
        require(worker["packageAsset"] == "packages/flutter_tinyasr/web/workers/tinyasr_worker.js", "worker package asset path mismatch")
        require(worker["urlPath"] == "assets/" + worker["packageAsset"], "worker URL path mismatch")
        require(worker["sha256"] == sha256(worker_path), "worker SHA-256 mismatch")
        require(worker["sizeBytes"] == worker_path.stat().st_size, "worker size mismatch")
        require(worker["buildId"] == manifest["workerBuildId"], "worker build ID mismatch")
        require(f"const WORKER_BUILD_ID = '{worker['buildId']}';" in worker_text, "worker build ID constant mismatch")
        normalized_worker = re.sub(
            r"const WORKER_BUILD_ID = '[^']+';",
            "const WORKER_BUILD_ID = 'tinyasr-worker-source';",
            worker_text,
            count=1,
        )
        expected_build_id = "tinyasr-worker-" + hashlib.sha256(
            normalized_worker.encode("utf-8")
        ).hexdigest()[:16]
        require(worker["buildId"] == expected_build_id, "worker build ID is not bound to worker source")
        require(worker["protocolVersion"] == manifest["protocolVersion"] == 1, "worker protocol mismatch")
        require(worker["apiVersion"] == manifest["apiVersion"] == 10, "worker API mismatch")
        require("const PROTOCOL_VERSION = 1;" in worker_text, "worker source protocol version mismatch")
        require("const TINYASR_API_VERSION = 10;" in worker_text, "worker source API version mismatch")

        require(wasm["packageAsset"] == "packages/flutter_tinyasr/web/runtime/tinyasr.wasm", "Wasm package asset path mismatch")
        require(wasm["urlPath"] == "assets/" + wasm["packageAsset"], "Wasm URL path mismatch")
        require(wasm["contentType"] == "application/wasm", "Wasm MIME declaration mismatch")
        require(wasm["sha256"] == sha256(wasm_path), "Wasm SHA-256 mismatch")
        require(wasm["sizeBytes"] == wasm_path.stat().st_size, "Wasm size mismatch")
        require(wasm_path.read_bytes()[:8] == b"\x00asm\x01\x00\x00\x00", "Wasm magic/version mismatch")
        require(manifest["build"]["recipe"] == "scripts/build_web_candidate.sh", "Wasm build recipe path mismatch")
        require(manifest["build"]["recipeSha256"] == sha256(build_recipe), "Wasm build recipe SHA-256 mismatch")
        require(manifest["build"]["target"] == "wasm32-unknown-unknown", "Wasm target mismatch")
        require(manifest["build"]["toolchain"] == "rustc/cargo 1.98.1", "Wasm toolchain mismatch")

        for patch in lock["localPatches"]:
            path = ROOT / patch["path"]
            require(path.is_file() and sha256(path) == patch["sha256"], f"pinned patch mismatch: {patch['path']}")
        license_record = next(item for item in lock["sourceFiles"] if item["path"] == "LICENSE")
        require(sha256(RUNTIME / "TINYASR-LICENSE.txt") == license_record["sha256"], "packaged TinyASR license does not match the pinned source")
        for notice in manifest["notices"]:
            require((ROOT / notice).is_file(), f"packaged source/notice reference is missing: {notice}")

        pubspec = (ROOT / "pubspec.yaml").read_text(encoding="utf-8")
        for path in ("web/runtime/assets.json", "web/runtime/tinyasr.wasm", "web/workers/tinyasr_worker.js"):
            require(re.search(rf"^\s*-\s*{re.escape(path)}\s*$", pubspec, re.MULTILINE) is not None, f"pubspec.yaml omits packaged asset: {path}")

        actual_runtime_files = {
            path.relative_to(ROOT).as_posix()
            for path in RUNTIME.rglob("*")
            if path.is_file()
        } | {worker_path.relative_to(ROOT).as_posix()}
        require(actual_runtime_files == EXPECTED_ASSETS, f"unexpected Web package files: {sorted(actual_runtime_files ^ EXPECTED_ASSETS)}")
    except (OSError, KeyError, TypeError, ValueError, StopIteration, json.JSONDecodeError) as error:
        print(f"Web asset validation failed: {error}", file=sys.stderr)
        return 1
    print("Web package inventory, upstream identity and source/artifact checksums passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
