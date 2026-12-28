#!/usr/bin/env python3
"""Validate the pinned TinyASR source identity and optional artifact manifest."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Any


HEX_40 = re.compile(r"^[0-9a-f]{40}$")
HEX_64 = re.compile(r"^[0-9a-f]{64}$")
DEFAULT_LOCK = Path(__file__).resolve().parents[1] / "native/upstream/tinyasr.lock.json"


def _git(source_dir: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", "-C", str(source_dir), *args],
        check=False,
        capture_output=True,
        text=True,
    )


def _normalize_repository(value: str) -> str:
    return value.removesuffix(".git").rstrip("/").lower()


def _read_manifest_subset(path: Path) -> dict[str, dict[str, Any]]:
    """Read the simple Cargo.toml keys needed here without a TOML dependency."""
    sections: dict[str, dict[str, Any]] = {}
    current: str | None = None
    relevant = {
        "package": {"name", "version", "edition", "license"},
        "lib": {"crate-type"},
        "features": {"default", "std", "c-api"},
        "dependencies": set(),
    }
    for line_number, original in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = original.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("[") and line.endswith("]"):
            current = line[1:-1].strip()
            if current in relevant:
                sections.setdefault(current, {})
            continue
        if current not in relevant or "=" not in line:
            continue
        key, raw_value = (part.strip() for part in line.split("=", 1))
        if key not in relevant[current]:
            continue
        try:
            value = json.loads(raw_value)
        except json.JSONDecodeError as error:
            raise ValueError(
                f"unsupported Cargo.toml value at line {line_number} for {current}.{key}"
            ) from error
        sections[current][key] = value
    return sections


def _read_json(path: Path, label: str, errors: list[str]) -> dict[str, Any] | None:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        errors.append(f"cannot read {label} {path}: {error}")
        return None
    if not isinstance(value, dict):
        errors.append(f"{label} must be a JSON object: {path}")
        return None
    return value


def _validate_artifact(
    manifest: dict[str, Any], lock: dict[str, Any], errors: list[str]
) -> None:
    required = {
        "schemaVersion",
        "artifactId",
        "artifactKind",
        "upstream",
        "wrapper",
        "buildRecipe",
        "apiVersion",
        "target",
        "toolchain",
        "build",
        "artifact",
        "correspondingSource",
        "noticeReferences",
    }
    missing = sorted(required - manifest.keys())
    if missing:
        errors.append(f"artifact manifest is missing required fields: {', '.join(missing)}")
    if manifest.get("schemaVersion") != 1:
        errors.append("artifact manifest schemaVersion must be 1")
    if manifest.get("artifactKind") not in {"native-library", "wasm-module"}:
        errors.append("artifactKind must be native-library or wasm-module")

    expected_commit = lock.get("commit")
    runtime = lock.get("runtime")
    expected_api = runtime.get("cApiVersion") if isinstance(runtime, dict) else None
    upstream = manifest.get("upstream")
    if not isinstance(upstream, dict):
        errors.append("artifact manifest requires an upstream object")
        return
    if upstream.get("repository") != lock.get("repository"):
        errors.append("artifact upstream repository does not match tinyasr.lock.json")
    if upstream.get("commit") != expected_commit:
        errors.append(
            "artifact upstream commit does not match tinyasr.lock.json; rebuild the artifact"
        )
    if upstream.get("apiVersion") != expected_api or manifest.get("apiVersion") != expected_api:
        errors.append(
            f"artifact API identity must be version {expected_api} from tinyasr.lock.json"
        )

    wrapper = manifest.get("wrapper")
    if not isinstance(wrapper, dict) or not HEX_40.fullmatch(
        str(wrapper.get("commit", ""))
    ):
        errors.append("artifact manifest requires a full wrapper source commit")
    elif not HEX_64.fullmatch(str(wrapper.get("sourceSha256", ""))):
        errors.append("artifact manifest requires a 64-character wrapper source SHA-256")

    recipe = manifest.get("buildRecipe")
    if not isinstance(recipe, dict) or not recipe.get("path") or not HEX_64.fullmatch(
        str(recipe.get("sha256", ""))
    ):
        errors.append("artifact manifest requires a 64-character build recipe SHA-256")

    artifact = manifest.get("artifact")
    if (
        not isinstance(artifact, dict)
        or not HEX_64.fullmatch(str(artifact.get("sha256", "")))
        or not isinstance(artifact.get("sizeBytes"), int)
        or artifact.get("sizeBytes", 0) < 1
    ):
        errors.append("artifact manifest requires a 64-character artifact SHA-256")

    target = manifest.get("target")
    if (
        not isinstance(target, dict)
        or target.get("platform") not in {"android", "ios", "macos", "windows", "linux", "web"}
        or not isinstance(target.get("triple"), str)
        or not target["triple"]
    ):
        errors.append("artifact manifest requires a supported target platform and target triple")

    toolchain = manifest.get("toolchain")
    if (
        not isinstance(toolchain, dict)
        or not isinstance(toolchain.get("name"), str)
        or not toolchain["name"]
        or not isinstance(toolchain.get("version"), str)
        or not toolchain["version"]
    ):
        errors.append("artifact manifest requires an exact toolchain name and version")

    build = manifest.get("build")
    if (
        not isinstance(build, dict)
        or not isinstance(build.get("profile"), str)
        or not build["profile"]
        or not isinstance(build.get("features"), list)
        or not isinstance(build.get("flags"), list)
    ):
        errors.append("artifact manifest requires profile, feature list and build flags")

    sources = manifest.get("correspondingSource")
    if not isinstance(sources, list) or not sources:
        errors.append("artifact manifest requires corresponding-source references")
    notices = manifest.get("noticeReferences")
    if not isinstance(notices, list) or not notices or any(
        not isinstance(item, str) or not item for item in notices
    ):
        errors.append("artifact manifest requires non-empty notice/license references")


def validate(
    lock_path: Path,
    source_dir: Path | None = None,
    artifact_manifest_path: Path | None = None,
) -> list[str]:
    errors: list[str] = []
    lock = _read_json(lock_path, "upstream lock", errors)
    if lock is None:
        return errors

    if lock.get("schemaVersion") != 1:
        errors.append("unsupported upstream lock schemaVersion; expected 1")
    commit = lock.get("commit")
    if not isinstance(commit, str) or not HEX_40.fullmatch(commit):
        errors.append("upstream commit must be a full lowercase 40-character Git SHA")
    runtime = lock.get("runtime")
    if not isinstance(runtime, dict):
        errors.append("upstream lock requires a runtime object")
        runtime = {}
    api_version = runtime.get("cApiVersion")
    if not isinstance(api_version, int) or api_version < 1:
        errors.append("runtime.cApiVersion must be a positive integer")

    files = lock.get("sourceFiles")
    if not isinstance(files, list) or not files:
        errors.append("upstream lock requires a non-empty sourceFiles list")
        files = []
    seen_paths: set[str] = set()
    for entry in files:
        if not isinstance(entry, dict):
            errors.append("each sourceFiles entry must be an object")
            continue
        path = entry.get("path")
        checksum = entry.get("sha256")
        if not isinstance(path, str) or not path or path.startswith("/") or ".." in Path(path).parts:
            errors.append(f"unsafe or missing source file path: {path!r}")
            continue
        if path in seen_paths:
            errors.append(f"duplicate source file in lock: {path}")
        seen_paths.add(path)
        if not isinstance(checksum, str) or not HEX_64.fullmatch(checksum):
            errors.append(f"invalid SHA-256 in lock for {path}")

    patches = lock.get("localPatches")
    if not isinstance(patches, list):
        errors.append("localPatches must be an array, including when empty")
        patches = []
    project_root = lock_path.resolve().parents[2]
    for patch in patches:
        if not isinstance(patch, dict):
            errors.append("each localPatches entry must be an object")
            continue
        path = patch.get("path")
        checksum = patch.get("sha256")
        if not isinstance(path, str) or not path or path.startswith("/") or ".." in Path(path).parts:
            errors.append(f"unsafe or missing local patch path: {path!r}")
            continue
        if not isinstance(checksum, str) or not HEX_64.fullmatch(checksum):
            errors.append(f"invalid SHA-256 for local patch {path}")
        elif source_dir is not None:
            patch_path = project_root / path
            if not patch_path.is_file():
                errors.append(f"listed local patch is missing: {patch_path}")
            elif hashlib.sha256(patch_path.read_bytes()).hexdigest() != checksum:
                errors.append(f"local patch SHA-256 mismatch: {path}")

    if source_dir is not None:
        top = _git(source_dir, "rev-parse", "--show-toplevel")
        if top.returncode != 0:
            errors.append(f"source directory is not a Git checkout: {source_dir}")
        else:
            checkout = Path(top.stdout.strip())
            head = _git(checkout, "rev-parse", "HEAD")
            if head.returncode != 0 or head.stdout.strip() != commit:
                actual = head.stdout.strip() if head.returncode == 0 else "unavailable"
                errors.append(
                    f"source checkout is {actual}, expected pinned commit {commit}; "
                    "fetch and check out the exact SHA"
                )
            origin = _git(checkout, "remote", "get-url", "origin")
            expected_repo = _normalize_repository(str(lock.get("repository", "")))
            if origin.returncode != 0 or _normalize_repository(origin.stdout.strip()) != expected_repo:
                actual = origin.stdout.strip() if origin.returncode == 0 else "missing origin"
                errors.append(
                    f"source origin is {actual}, expected {lock.get('repository')}"
                )
            dirty = _git(checkout, "status", "--porcelain", "--untracked-files=no")
            if dirty.returncode != 0 or dirty.stdout.strip():
                errors.append("source checkout has tracked changes; validate a clean pinned checkout")

        for entry in files:
            if not isinstance(entry, dict) or not isinstance(entry.get("path"), str):
                continue
            path = source_dir / entry["path"]
            if not path.is_file():
                errors.append(f"pinned source file is missing: {entry['path']}")
                continue
            actual = hashlib.sha256(path.read_bytes()).hexdigest()
            if actual != entry.get("sha256"):
                errors.append(
                    f"SHA-256 mismatch for {entry['path']}: expected {entry.get('sha256')}, "
                    f"found {actual}; recheck the pinned commit and lock update"
                )

        cargo_path = source_dir / "Cargo.toml"
        if cargo_path.is_file():
            try:
                cargo = _read_manifest_subset(cargo_path)
            except (OSError, ValueError) as error:
                errors.append(f"cannot parse pinned Cargo.toml: {error}")
            else:
                package = cargo.get("package", {})
                library = cargo.get("lib", {})
                features = cargo.get("features", {})
                checks = [
                    (package.get("name"), runtime.get("crateName"), "Cargo package name"),
                    (package.get("version"), runtime.get("crateVersion"), "Cargo package version"),
                    (package.get("edition"), runtime.get("edition"), "Cargo edition"),
                    (package.get("license"), runtime.get("license"), "Cargo package license"),
                    (library.get("crate-type", []), runtime.get("crateTypes"), "crate types"),
                    (features.get("default", []), runtime.get("defaultFeatures"), "default features"),
                    (sorted(features.keys() - {"default"}), sorted(runtime.get("availableFeatures", [])), "available features"),
                    (sorted(cargo.get("dependencies", {}).keys()), sorted(runtime.get("declaredDependencies", [])), "declared dependencies"),
                ]
                for actual, expected, label in checks:
                    if actual != expected:
                        errors.append(
                            f"pinned {label} mismatch: lock expects {expected!r}, Cargo.toml has {actual!r}"
                        )

        header_path = source_dir / "include/tinyasr.h"
        version_symbol = runtime.get("cApiVersionSymbol", "tinyasr_version")
        if header_path.is_file() and not re.search(
            rf"\buint32_t\s+{re.escape(str(version_symbol))}\s*\(\s*void\s*\)",
            header_path.read_text(encoding="utf-8"),
        ):
            errors.append(f"include/tinyasr.h does not declare {version_symbol}(void)")

        lib_path = source_dir / "src/lib.rs"
        if lib_path.is_file():
            match = re.search(
                r"pub\s+fn\s+version\s*\(\s*\)\s*->\s*u32\s*\{\s*(\d+)\s*\}",
                lib_path.read_text(encoding="utf-8"),
                re.DOTALL,
            )
            if match is None:
                errors.append("cannot find the pinned Rust runtime version() implementation")
            elif int(match.group(1)) != api_version:
                errors.append(
                    f"Rust runtime API mismatch: lock expects {api_version}, "
                    f"src/lib.rs implements {match.group(1)}"
                )

        ffi_path = source_dir / "src/ffi.rs"
        if ffi_path.is_file() and not re.search(
            rf"\bfn\s+{re.escape(str(version_symbol))}\s*\(",
            ffi_path.read_text(encoding="utf-8"),
        ):
            errors.append(f"src/ffi.rs does not export the locked {version_symbol} symbol")

        if runtime.get("cargoLockPresent") is False and isinstance(commit, str):
            tracked_lock = _git(source_dir, "cat-file", "-e", f"{commit}:Cargo.lock")
            if tracked_lock.returncode == 0:
                errors.append("Cargo.lock is present at the pinned commit; update the lock inventory")

    if artifact_manifest_path is not None:
        manifest = _read_json(artifact_manifest_path, "artifact manifest", errors)
        if manifest is not None:
            _validate_artifact(manifest, lock, errors)

    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lock", type=Path, default=DEFAULT_LOCK)
    parser.add_argument("--source-dir", type=Path, help="clean Git checkout of the pinned upstream commit")
    parser.add_argument("--artifact-manifest", type=Path, help="optional built artifact manifest to check")
    args = parser.parse_args(argv)

    errors = validate(args.lock, args.source_dir, args.artifact_manifest)
    if errors:
        for error in errors:
            print(f"ERROR: {error}", file=sys.stderr)
        return 1

    lock = json.loads(args.lock.read_text(encoding="utf-8"))
    if args.source_dir is None:
        print(
            f"Lock structure valid for {lock['repository']}@{lock['commit']}; "
            "source/header checks were not run (provide --source-dir)."
        )
    else:
        print(
            f"Validated {lock['repository']}@{lock['commit']}: "
            f"API {lock['runtime']['cApiVersion']}, {len(lock['sourceFiles'])} source checksums, "
            f"{len(lock['localPatches'])} local patches."
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
