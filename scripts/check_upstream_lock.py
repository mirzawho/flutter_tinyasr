#!/usr/bin/env python3
"""Validate the pinned TinyASR source identity and optional artifact manifest."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path, PurePosixPath, PureWindowsPath
from typing import Any


HEX_40 = re.compile(r"^[0-9a-f]{40}$")
HEX_64 = re.compile(r"^[0-9a-f]{64}$")
HEX_40_OR_64 = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")
DEFAULT_LOCK = Path(__file__).resolve().parents[1] / "native/upstream/tinyasr.lock.json"


def _git(source_dir: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", "-C", str(source_dir), *args],
        check=False,
        capture_output=True,
        text=True,
    )


def _git_blob(source_dir: Path, object_name: str) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        ["git", "-C", str(source_dir), "cat-file", "blob", object_name],
        check=False,
        capture_output=True,
    )


def _normalize_repository(value: str) -> str:
    return value.removesuffix(".git").rstrip("/").lower()


def _is_repository_uri(value: Any) -> bool:
    return isinstance(value, str) and bool(
        re.fullmatch(r"https?://[^/\s?#@]+/[^\s?#\x00-\x1f\x7f]+", value)
    )


def _is_safe_repo_path(value: Any) -> bool:
    if (
        not isinstance(value, str)
        or not value
        or "\\" in value
        or ":" in value
        or any(ord(character) < 0x20 or ord(character) == 0x7F for character in value)
    ):
        return False
    posix = PurePosixPath(value)
    windows = PureWindowsPath(value)
    return (
        posix.as_posix() == value
        and bool(posix.parts)
        and not posix.is_absolute()
        and not windows.drive
        and not windows.root
        and all(part not in {".", ".."} for part in posix.parts)
    )


def _source_digest(files: list[dict[str, str]]) -> str:
    """Hash path/content-hash pairs using an unambiguous canonical byte stream."""
    digest = hashlib.sha256()
    for entry in sorted(files, key=lambda item: item["path"].encode("utf-8")):
        digest.update(entry["path"].encode("utf-8"))
        digest.update(b"\0")
        digest.update(entry["sha256"].encode("ascii"))
        digest.update(b"\n")
    return digest.hexdigest()


def _check_allowed_keys(
    value: dict[str, Any], label: str, allowed: set[str], errors: list[str]
) -> None:
    unknown = sorted(set(value) - allowed)
    if unknown:
        errors.append(f"{label} contains unsupported fields: {', '.join(unknown)}")


def _read_manifest_subset(path: Path) -> dict[str, dict[str, Any]]:
    """Read the simple Cargo.toml keys needed here without a TOML dependency."""
    sections: dict[str, dict[str, Any]] = {}
    current: str | None = None
    relevant = {
        "package": {"name", "version", "edition", "license", "license-file"},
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
    _check_allowed_keys(manifest, "artifact manifest", required, errors)
    if type(manifest.get("schemaVersion")) is not int or manifest.get("schemaVersion") != 1:
        errors.append("artifact manifest schemaVersion must be 1")
    if not isinstance(manifest.get("artifactId"), str) or not manifest["artifactId"]:
        errors.append("artifact manifest requires a non-empty artifactId")
    kind = manifest.get("artifactKind")
    if not isinstance(kind, str) or kind not in {"native-library", "wasm-module"}:
        errors.append("artifactKind must be native-library or wasm-module")

    expected_commit = lock.get("commit")
    runtime = lock.get("runtime")
    expected_api = runtime.get("cApiVersion") if isinstance(runtime, dict) else None
    upstream = manifest.get("upstream")
    if not isinstance(upstream, dict):
        errors.append("artifact manifest requires an upstream object")
        return
    _check_allowed_keys(
        upstream, "artifact manifest upstream", {"repository", "commit", "apiVersion"}, errors
    )
    if upstream.get("repository") != lock.get("repository"):
        errors.append("artifact upstream repository does not match tinyasr.lock.json")
    if upstream.get("commit") != expected_commit:
        errors.append(
            "artifact upstream commit does not match tinyasr.lock.json; rebuild the artifact"
        )
    if (
        type(upstream.get("apiVersion")) is not int
        or upstream.get("apiVersion", 0) < 1
        or type(manifest.get("apiVersion")) is not int
        or manifest.get("apiVersion", 0) < 1
        or upstream.get("apiVersion") != expected_api
        or manifest.get("apiVersion") != expected_api
    ):
        errors.append(
            f"artifact API identity must be version {expected_api} from tinyasr.lock.json"
        )

    wrapper = manifest.get("wrapper")
    if not isinstance(wrapper, dict):
        errors.append("artifact manifest requires a wrapper object")
    else:
        _check_allowed_keys(
            wrapper, "artifact manifest wrapper", {"repository", "commit", "sourceSha256"}, errors
        )
        if not _is_repository_uri(wrapper.get("repository")):
            errors.append("artifact manifest requires a wrapper repository URI")
        if not isinstance(wrapper.get("commit"), str) or not HEX_40_OR_64.fullmatch(
            wrapper["commit"]
        ):
            errors.append("artifact manifest requires a full wrapper source commit")
        if not isinstance(wrapper.get("sourceSha256"), str) or not HEX_64.fullmatch(
            wrapper["sourceSha256"]
        ):
            errors.append("artifact manifest requires a 64-character wrapper source SHA-256")

    recipe = manifest.get("buildRecipe")
    if (
        not isinstance(recipe, dict)
        or not _is_safe_repo_path(recipe.get("path"))
        or not isinstance(recipe.get("sha256"), str)
        or not HEX_64.fullmatch(recipe["sha256"])
    ):
        errors.append(
            "artifact manifest requires a safe repository-relative build recipe path and SHA-256"
        )
    else:
        _check_allowed_keys(recipe, "artifact manifest buildRecipe", {"path", "sha256"}, errors)

    artifact = manifest.get("artifact")
    if (
        not isinstance(artifact, dict)
        or not _is_safe_repo_path(artifact.get("path"))
        or not isinstance(artifact.get("sha256"), str)
        or not HEX_64.fullmatch(artifact["sha256"])
        or type(artifact.get("sizeBytes")) is not int
        or artifact.get("sizeBytes", 0) < 1
    ):
        errors.append(
            "artifact manifest requires a 64-character artifact SHA-256 and positive integer sizeBytes"
        )
    else:
        _check_allowed_keys(
            artifact, "artifact manifest artifact", {"path", "sha256", "sizeBytes"}, errors
        )

    target = manifest.get("target")
    if (
        not isinstance(target, dict)
        or not isinstance(target.get("platform"), str)
        or target.get("platform") not in {"android", "ios", "macos", "windows", "linux", "web"}
        or not isinstance(target.get("triple"), str)
        or not target["triple"]
    ):
        errors.append("artifact manifest requires a supported target platform and target triple")
    else:
        _check_allowed_keys(target, "artifact manifest target", {"platform", "triple"}, errors)

    toolchain = manifest.get("toolchain")
    if (
        not isinstance(toolchain, dict)
        or not isinstance(toolchain.get("name"), str)
        or not toolchain["name"]
        or not isinstance(toolchain.get("version"), str)
        or not toolchain["version"]
    ):
        errors.append("artifact manifest requires an exact toolchain name and version")
    else:
        if not isinstance(toolchain.get("sdk", ""), str):
            errors.append("artifact manifest toolchain.sdk must be a string when present")
        _check_allowed_keys(
            toolchain, "artifact manifest toolchain", {"name", "version", "sdk"}, errors
        )

    build = manifest.get("build")
    if (
        not isinstance(build, dict)
        or not isinstance(build.get("profile"), str)
        or not build["profile"]
        or not isinstance(build.get("features"), list)
        or any(not isinstance(item, str) or not item for item in build["features"])
        or not isinstance(build.get("flags"), list)
        or any(not isinstance(item, str) for item in build["flags"])
    ):
        errors.append("artifact manifest requires profile, feature list and build flags")
    else:
        if not isinstance(build.get("configuration", ""), str):
            errors.append("artifact manifest build.configuration must be a string when present")
        _check_allowed_keys(
            build,
            "artifact manifest build",
            {"profile", "features", "flags", "configuration"},
            errors,
        )
        features = build["features"]
        runtime_features = runtime.get("availableFeatures", []) if isinstance(runtime, dict) else []
        if not isinstance(runtime_features, list) or any(
            not isinstance(feature, str) for feature in runtime_features
        ):
            runtime_features = []
        unknown = sorted(set(features) - set(runtime_features))
        if unknown:
            errors.append(
                "artifact manifest uses features absent from tinyasr.lock.json: "
                + ", ".join(unknown)
            )
        if len(set(features)) != len(features):
            errors.append("artifact manifest build features must not contain duplicates")
        if "c-api" not in features:
            errors.append("artifact manifest build features must include c-api for the runtime ABI")

    sources = manifest.get("correspondingSource")
    source_records: list[tuple[str, str, list[dict[str, str]]]] = []
    if not isinstance(sources, list) or not sources:
        errors.append("artifact manifest requires corresponding-source references")
    else:
        for index, source in enumerate(sources):
            label = f"correspondingSource[{index}]"
            if not isinstance(source, dict):
                errors.append(f"artifact manifest {label} must be an object")
                continue
            _check_allowed_keys(
                source,
                f"artifact manifest {label}",
                {"repository", "commit", "archivePath", "archiveSha256", "files"},
                errors,
            )
            repository = source.get("repository")
            source_commit = source.get("commit")
            archive_path = source.get("archivePath")
            archive_sha256 = source.get("archiveSha256")
            if not _is_repository_uri(repository):
                errors.append(f"artifact manifest {label} requires a repository URI")
            if not isinstance(source_commit, str) or not HEX_40_OR_64.fullmatch(source_commit):
                errors.append(f"artifact manifest {label} requires a full source commit")
            if not _is_safe_repo_path(archive_path):
                errors.append(f"artifact manifest {label} requires a safe corresponding-source archive path")
            if not isinstance(archive_sha256, str) or not HEX_64.fullmatch(archive_sha256):
                errors.append(f"artifact manifest {label} requires a corresponding-source archive SHA-256")
            files = source.get("files")
            source_files: list[dict[str, str]] = []
            seen_paths: set[str] = set()
            source_files_valid = isinstance(files, list) and bool(files)
            if not source_files_valid:
                errors.append(f"artifact manifest {label} requires non-empty source files")
                continue
            for file_index, file_entry in enumerate(files):
                file_label = f"{label}.files[{file_index}]"
                if not isinstance(file_entry, dict):
                    errors.append(f"artifact manifest {file_label} must be an object")
                    source_files_valid = False
                    continue
                _check_allowed_keys(file_entry, file_label, {"path", "sha256"}, errors)
                path = file_entry.get("path")
                file_sha = file_entry.get("sha256")
                if not _is_safe_repo_path(path):
                    errors.append(f"artifact manifest {file_label} requires a safe source path")
                    source_files_valid = False
                    continue
                if path in seen_paths:
                    errors.append(f"artifact manifest {label} repeats source path {path}")
                    source_files_valid = False
                seen_paths.add(path)
                if not isinstance(file_sha, str) or not HEX_64.fullmatch(file_sha):
                    errors.append(f"artifact manifest {file_label} requires a file SHA-256")
                    source_files_valid = False
                    continue
                source_files.append({"path": path, "sha256": file_sha})

            if isinstance(repository, str) and isinstance(source_commit, str):
                source_records.append(
                    (repository, source_commit, source_files if source_files_valid else [])
                )

    wrapper_repository = wrapper.get("repository") if isinstance(wrapper, dict) else None
    wrapper_commit = wrapper.get("commit") if isinstance(wrapper, dict) else None
    source_identities = [(repository, commit) for repository, commit, _ in source_records]
    if isinstance(wrapper_repository, str) and isinstance(wrapper_commit, str):
        wrapper_identity = (wrapper_repository, wrapper_commit)
        if wrapper_identity not in source_identities:
            errors.append("correspondingSource must include the declared wrapper repository and commit")
        matching_wrapper_sources = [
            files
            for repository, commit, files in source_records
            if (repository, commit) == wrapper_identity and files
        ]
        if not matching_wrapper_sources:
            errors.append("correspondingSource must include a complete wrapper file inventory")
        elif len(matching_wrapper_sources) == 1:
            expected_wrapper_digest = _source_digest(matching_wrapper_sources[0])
            if wrapper.get("sourceSha256") != expected_wrapper_digest:
                errors.append(
                    "wrapper.sourceSha256 does not match the canonical wrapper file inventory"
                )
        else:
            errors.append("correspondingSource must include exactly one wrapper source inventory")

    upstream_repository = lock.get("repository")
    if isinstance(expected_commit, str) and isinstance(upstream_repository, str):
        if (upstream_repository, expected_commit) not in source_identities:
            errors.append("correspondingSource must include the pinned upstream repository and commit")

    notices = manifest.get("noticeReferences")
    if not isinstance(notices, list) or not notices or any(
        not isinstance(item, str) or not item for item in notices
    ):
        errors.append("artifact manifest requires non-empty notice/license references")

    kind = manifest.get("artifactKind")
    platform = target.get("platform") if isinstance(target, dict) else None
    if kind == "native-library" and platform == "web":
        errors.append("native-library artifacts cannot target web; use wasm-module")
    if kind == "wasm-module" and platform != "web":
        errors.append("wasm-module artifacts must target web")


def validate(
    lock_path: Path,
    source_dir: Path | None = None,
    artifact_manifest_path: Path | None = None,
) -> list[str]:
    errors: list[str] = []
    lock = _read_json(lock_path, "upstream lock", errors)
    if lock is None:
        return errors

    if type(lock.get("schemaVersion")) is not int or lock.get("schemaVersion") != 1:
        errors.append("unsupported upstream lock schemaVersion; expected 1")
    commit = lock.get("commit")
    if not isinstance(commit, str) or not HEX_40.fullmatch(commit):
        errors.append("upstream commit must be a full lowercase 40-character Git SHA")
    runtime = lock.get("runtime")
    if not isinstance(runtime, dict):
        errors.append("upstream lock requires a runtime object")
        runtime = {}
    api_version = runtime.get("cApiVersion")
    if type(api_version) is not int or api_version < 1:
        errors.append("runtime.cApiVersion must be a positive integer")
    available_features = runtime.get("availableFeatures")
    if not isinstance(available_features, list) or any(
        not isinstance(feature, str) or not feature for feature in available_features
    ):
        errors.append("runtime.availableFeatures must be a list of non-empty feature names")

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
        blob_checksum = entry.get("gitBlobSha1")
        if not _is_safe_repo_path(path):
            errors.append(f"unsafe or missing source file path: {path!r}")
            continue
        if path in seen_paths:
            errors.append(f"duplicate source file in lock: {path}")
        seen_paths.add(path)
        if not isinstance(checksum, str) or not HEX_64.fullmatch(checksum):
            errors.append(f"invalid SHA-256 in lock for {path}")
        if not isinstance(blob_checksum, str) or not HEX_40.fullmatch(blob_checksum):
            errors.append(f"invalid Git blob SHA-1 in lock for {path}")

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
        if not _is_safe_repo_path(path):
            errors.append(f"unsafe or missing local patch path: {path!r}")
            continue
        if not isinstance(checksum, str) or not HEX_64.fullmatch(checksum):
            errors.append(f"invalid SHA-256 for local patch {path}")
        elif source_dir is not None:
            patch_path = (project_root / path).resolve()
            try:
                patch_path.relative_to(project_root.resolve())
            except ValueError:
                errors.append(f"local patch path resolves outside the repository: {path}")
                continue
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
            path = entry["path"]
            object_name = f"{commit}:{path}"
            tree_entry = _git(source_dir, "cat-file", "-e", object_name)
            if tree_entry.returncode != 0:
                errors.append(f"pinned source file is not present in the pinned Git tree: {path}")
                continue
            blob_id = _git(source_dir, "rev-parse", object_name)
            if blob_id.returncode != 0:
                errors.append(f"cannot resolve pinned Git blob for {path}")
                continue
            if blob_id.stdout.strip() != entry.get("gitBlobSha1"):
                errors.append(
                    f"Git blob SHA-1 mismatch for {path}: expected {entry.get('gitBlobSha1')}, "
                    f"found {blob_id.stdout.strip()}"
                )
            blob = _git_blob(source_dir, object_name)
            if blob.returncode != 0:
                errors.append(f"cannot read pinned Git blob for {path}")
                continue
            actual = hashlib.sha256(blob.stdout).hexdigest()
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
                    (package.get("license-file"), runtime.get("licenseFile"), "Cargo license file"),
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
