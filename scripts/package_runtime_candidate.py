#!/usr/bin/env python3
"""Package a native or Web runtime with verified source and notice provenance."""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import pathlib
import re
import subprocess
import sys
import tarfile
import tempfile
import zipfile
from typing import Any

import check_upstream_lock
import package_tinyasr_corresponding_source as source_package


ROOT = pathlib.Path(__file__).resolve().parents[1]
LOCK_PATH = ROOT / "native/upstream/tinyasr.lock.json"
SOURCE_BUNDLE_PATH = "corresponding-source/tinyasr-corresponding-source.zip"
NOTICE_PATHS = (
    "LICENSE",
    "LICENSING.md",
    "THIRD_PARTY_NOTICES.md",
    "LICENSES/GPL-3.0-or-later.txt",
    "LICENSES/MPL-2.0.txt",
    "LICENSES/TinyASR-App-Store-Exception.md",
    "LICENSES/SILERO-VAD-MIT.txt",
    "LICENSES/FLUTTER-BSD-3-CLAUSE.txt",
    "native/upstream/NOTICE.md",
    "native/upstream/README.md",
    "native/upstream/tinyasr.lock.json",
    "native/upstream/rust-dependencies.json",
    "web/runtime/NOTICE.md",
    "web/runtime/TINYASR-LICENSE.txt",
)
SOURCE_TARGET_IDENTITY = {
    "web": ("web", "wasm32-unknown-unknown"),
    "linux-x86_64": ("linux", "x86_64-unknown-linux-gnu"),
    "windows-x64": ("windows", "x86_64-pc-windows-msvc"),
    "macos-arm64": ("macos", "aarch64-apple-darwin"),
}
HEX_40_OR_64 = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")
HEX_64 = re.compile(r"^[0-9a-f]{64}$")


def fail(message: str) -> None:
    raise ValueError(message)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def source_digest(files: list[dict[str, str]]) -> str:
    digest = hashlib.sha256()
    for item in sorted(files, key=lambda record: record["path"].encode("utf-8")):
        digest.update(item["path"].encode("utf-8"))
        digest.update(b"\0")
        digest.update(item["sha256"].encode("ascii"))
        digest.update(b"\n")
    return digest.hexdigest()


def _git(*args: str) -> str:
    return subprocess.check_output(["git", "-C", str(ROOT), *args], text=True).strip()


def repository_uri() -> str:
    remote = _git("remote", "get-url", "origin")
    if remote.startswith("git@github.com:"):
        remote = f"https://github.com/{remote.removeprefix('git@github.com:')}"
    if remote.endswith(".git"):
        remote = remote[:-4]
    if not check_upstream_lock._is_repository_uri(remote):
        fail("origin must be an HTTPS GitHub repository URL without credentials or query data")
    return remote


def safe_path(value: str) -> str:
    if not check_upstream_lock._is_safe_repo_path(value):
        fail(f"unsafe candidate path: {value}")
    return value


def upstream_files(source_bundle: zipfile.ZipFile, source_manifest: dict[str, Any]) -> list[dict[str, str]]:
    archive_path = source_manifest["upstream"]["sourceArchivePath"]
    tar_bytes = source_bundle.read(safe_path(archive_path))
    result: list[dict[str, str]] = []
    seen: set[str] = set()
    with tarfile.open(fileobj=io.BytesIO(tar_bytes), mode="r:") as archive:
        for member in archive.getmembers():
            if not member.isfile() or not member.name.startswith("tinyasr/"):
                continue
            relative = safe_path(member.name.removeprefix("tinyasr/"))
            if relative in seen:
                fail(f"duplicate upstream source path: {relative}")
            seen.add(relative)
            content_file = archive.extractfile(member)
            if content_file is None:
                fail(f"cannot read upstream source file: {relative}")
            result.append({"path": relative, "sha256": sha256(content_file.read())})
    if not result:
        fail("corresponding-source archive contains no upstream files")
    return sorted(result, key=lambda item: item["path"].encode("utf-8"))


def _verify_wrapper_commit(
    source_bundle: zipfile.ZipFile, wrapper_files: list[dict[str, str]]
) -> tuple[str, str]:
    commit = _git("rev-parse", "HEAD")
    if not HEX_40_OR_64.fullmatch(commit):
        fail("wrapper HEAD is not a full Git commit in its repository object format")
    for item in wrapper_files:
        path = safe_path(item["path"])
        committed = subprocess.check_output(
            ["git", "-C", str(ROOT), "cat-file", "blob", f"HEAD:{path}"]
        )
        archived = source_bundle.read(f"wrapper/{path}")
        if sha256(committed) != item["sha256"] or committed != archived:
            fail(f"corresponding-source wrapper file does not match HEAD: {path}")
    return repository_uri(), commit


def make_manifest(
    *,
    artifact: pathlib.Path,
    source_bundle_path: pathlib.Path,
    source_manifest: dict[str, Any],
    artifact_id: str,
    platform: str,
    triple: str,
    toolchain_name: str,
    toolchain_version: str,
    toolchain_sdk: str | None,
    recipe_path: str,
    profile: str,
    features: list[str],
    flags: list[str],
    configuration: str | None,
    notice_references: list[str],
) -> dict[str, Any]:
    locked = json.loads(LOCK_PATH.read_text(encoding="utf-8"))
    upstream = source_manifest["upstream"]
    recipe = source_manifest["buildRecipe"]
    wrapper_files = source_manifest["wrapperFiles"]
    if recipe["path"] != recipe_path:
        fail("candidate recipe path differs from the corresponding-source recipe")
    if source_manifest["artifact"]["sha256"] != sha256(artifact.read_bytes()):
        fail("corresponding-source archive does not bind this artifact's exact bytes")
    if source_manifest["upstream"]["commit"] != locked["commit"]:
        fail("corresponding-source archive does not use the pinned TinyASR revision")
    if type(upstream["cApiVersion"]) is not int or upstream["cApiVersion"] != locked["runtime"]["cApiVersion"]:
        fail("corresponding-source archive API differs from the TinyASR lock")
    source_target = source_manifest["artifact"]["target"]
    if not isinstance(source_target, str) or (platform, triple) != SOURCE_TARGET_IDENTITY.get(
        source_target
    ):
        fail("candidate platform and triple do not match its corresponding-source target")

    with zipfile.ZipFile(source_bundle_path) as source_bundle:
        wrapper_repository, wrapper_commit = _verify_wrapper_commit(
            source_bundle, wrapper_files
        )
    wrapper_source_sha = source_digest(wrapper_files)
    if "c-api" not in features:
        fail("runtime candidate build features must include c-api")
    if any(feature not in locked["runtime"]["availableFeatures"] for feature in features):
        fail("runtime candidate uses a feature absent from tinyasr.lock.json")
    if not artifact.is_file() or artifact.stat().st_size < 1:
        fail("runtime artifact must be a non-empty regular file")
    if not artifact_id or any(ord(char) < 0x20 for char in artifact_id):
        fail("artifact ID must be non-empty and contain no control characters")

    source_archive_hash = sha256(source_bundle_path.read_bytes())
    source_archive = SOURCE_BUNDLE_PATH
    return {
        "schemaVersion": 1,
        "artifactId": artifact_id,
        "artifactKind": "wasm-module" if platform == "web" else "native-library",
        "upstream": {
            "repository": locked["repository"],
            "commit": locked["commit"],
            "apiVersion": locked["runtime"]["cApiVersion"],
        },
        "wrapper": {
            "repository": wrapper_repository,
            "commit": wrapper_commit,
            "sourceSha256": wrapper_source_sha,
        },
        "buildRecipe": {"path": recipe_path, "sha256": recipe["sha256"]},
        "apiVersion": locked["runtime"]["cApiVersion"],
        "target": {"platform": platform, "triple": triple},
        "toolchain": {
            "name": toolchain_name,
            "version": toolchain_version,
            **({"sdk": toolchain_sdk} if toolchain_sdk is not None else {}),
        },
        "build": {
            "profile": profile,
            "features": features,
            "flags": flags,
            **({"configuration": configuration} if configuration is not None else {}),
        },
        "artifact": {
            "path": f"runtime/{artifact.name}",
            "sha256": sha256(artifact.read_bytes()),
            "sizeBytes": artifact.stat().st_size,
        },
        "correspondingSource": [
            {
                "repository": upstream["repository"],
                "commit": upstream["commit"],
                "archivePath": source_archive,
                "archiveSha256": source_archive_hash,
                "files": upstream_files(zipfile.ZipFile(source_bundle_path), source_manifest),
            },
            {
                "repository": wrapper_repository,
                "commit": wrapper_commit,
                "archivePath": source_archive,
                "archiveSha256": source_archive_hash,
                "files": wrapper_files,
            },
        ],
        "noticeReferences": notice_references,
    }


def _read_manifest(path: pathlib.Path) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        fail(f"cannot read runtime artifact manifest: {error}")
    if not isinstance(value, dict):
        fail("runtime artifact manifest must be a JSON object")
    return value


def verify_candidate_archive(
    candidate_path: pathlib.Path,
    *,
    expected_platform: str | None = None,
    expected_triple: str | None = None,
) -> dict[str, Any]:
    try:
        with zipfile.ZipFile(candidate_path) as candidate:
            names_in_order = candidate.namelist()
            names = set(names_in_order)
            if len(names) != len(names_in_order):
                fail("candidate archive contains duplicate paths")
            for name in names:
                safe_path(name)
            required = {"artifact-manifest.json", "README.txt", "SHA256SUMS.txt"}
            if not required.issubset(names):
                fail("candidate archive is missing its manifest, readme, or checksum list")
            manifest = json.loads(candidate.read("artifact-manifest.json"))
            errors_path = None
            with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", suffix=".json", delete=False) as handle:
                json.dump(manifest, handle)
                errors_path = pathlib.Path(handle.name)
            try:
                errors = check_upstream_lock.validate(
                    LOCK_PATH, artifact_manifest_path=errors_path
                )
            finally:
                errors_path.unlink(missing_ok=True)
            if errors:
                fail("artifact manifest validation failed: " + "; ".join(errors))
            if expected_platform and manifest["target"]["platform"] != expected_platform:
                fail("candidate platform does not match the requested consumer target")
            if expected_triple and manifest["target"]["triple"] != expected_triple:
                fail("candidate target triple does not match the requested consumer target")

            artifact_path = safe_path(manifest["artifact"]["path"])
            if artifact_path not in names:
                fail("candidate archive is missing the manifest-declared runtime artifact")
            artifact_bytes = candidate.read(artifact_path)
            if (
                sha256(artifact_bytes) != manifest["artifact"]["sha256"]
                or len(artifact_bytes) != manifest["artifact"]["sizeBytes"]
            ):
                fail("candidate runtime artifact does not match its manifest checksum or size")

            sources = manifest["correspondingSource"]
            expected_source_identities = {
                (manifest["upstream"]["repository"], manifest["upstream"]["commit"]),
                (manifest["wrapper"]["repository"], manifest["wrapper"]["commit"]),
            }
            source_identities = {
                (item["repository"], item["commit"]) for item in sources
            }
            if len(sources) != 2 or source_identities != expected_source_identities:
                fail("candidate must contain one pinned upstream and one wrapper source record")
            archive_paths = {safe_path(item["archivePath"]) for item in sources}
            if len(archive_paths) != 1:
                fail("candidate source records must reference the same complete source archive")
            source_archive_path = next(iter(archive_paths))
            if source_archive_path not in names:
                fail("candidate archive is missing the manifest-declared corresponding source")
            source_bytes = candidate.read(source_archive_path)
            if any(item["archiveSha256"] != sha256(source_bytes) for item in sources):
                fail("candidate corresponding-source archive checksum mismatch")
            try:
                with zipfile.ZipFile(io.BytesIO(source_bytes)) as source_bundle:
                    source_manifest = json.loads(source_bundle.read("source-manifest.json"))
                    source_target = source_manifest["artifact"]["target"]
                    if not isinstance(source_target, str) or (
                        manifest["target"]["platform"], manifest["target"]["triple"]
                    ) != SOURCE_TARGET_IDENTITY.get(source_target):
                        fail(
                            "candidate platform and triple do not match its corresponding-source target"
                        )
                    lock = json.loads(LOCK_PATH.read_text(encoding="utf-8"))
                    with tempfile.NamedTemporaryFile(suffix=".zip", delete=False) as handle:
                        source_path = pathlib.Path(handle.name)
                        handle.write(source_bytes)
                    try:
                        source_package.verify_source_bundle(
                            source_path,
                            expected_artifact_sha256=manifest["artifact"]["sha256"],
                            expected_target=source_target,
                            expected_lock=lock,
                        )
                    finally:
                        source_path.unlink(missing_ok=True)
            except (OSError, KeyError, TypeError, json.JSONDecodeError, zipfile.BadZipFile) as error:
                fail(f"candidate corresponding-source archive is invalid: {error}")

            with zipfile.ZipFile(io.BytesIO(source_bytes)) as source_bundle:
                source_manifest = json.loads(source_bundle.read("source-manifest.json"))
                upstream_data = source_bundle.read(source_manifest["upstream"]["sourceArchivePath"])
                with tarfile.open(fileobj=io.BytesIO(upstream_data), mode="r:") as upstream_tar:
                    upstream_entries: dict[str, bytes] = {}
                    for member in upstream_tar.getmembers():
                        if member.isfile() and member.name.startswith("tinyasr/"):
                            path = safe_path(member.name.removeprefix("tinyasr/"))
                            handle = upstream_tar.extractfile(member)
                            if handle is None or path in upstream_entries:
                                fail(f"invalid or duplicate upstream source member: {path}")
                            upstream_entries[path] = handle.read()
                source_entries = {
                    item["path"]: item["sha256"] for item in source_manifest["wrapperFiles"]
                }
                for source_record in sources:
                    if source_record["repository"] == manifest["upstream"]["repository"]:
                        expected_files = {
                            path: sha256(content) for path, content in upstream_entries.items()
                        }
                    elif source_record["repository"] == manifest["wrapper"]["repository"]:
                        expected_files = source_entries
                    else:
                        fail("candidate source record has an unrecognized source repository")
                    recorded = {item["path"]: item["sha256"] for item in source_record["files"]}
                    if recorded != expected_files:
                        fail("candidate corresponding-source file checksums are incomplete or mismatched")

                notice_references = manifest["noticeReferences"]
                expected_notices = {f"notices/{path}" for path in NOTICE_PATHS}
                if (
                    not isinstance(notice_references, list)
                    or any(not isinstance(path, str) for path in notice_references)
                    or len(notice_references) != len(set(notice_references))
                    or set(notice_references) != expected_notices
                ):
                    fail("candidate notice inventory is incomplete, duplicated, or unreviewed")
                for notice_path in notice_references:
                    path = safe_path(notice_path)
                    if path not in names or not path.startswith("notices/"):
                        fail(f"candidate notice reference is missing or unsafe: {path}")
                    source_path = path.removeprefix("notices/")
                    source_member = f"wrapper/{source_path}"
                    if source_member not in source_bundle.namelist():
                        fail(f"candidate notice has no matching corresponding source: {source_path}")
                    if candidate.read(path) != source_bundle.read(source_member):
                        fail(f"candidate notice differs from the corresponding source: {source_path}")

            expected_names = {
                "artifact-manifest.json",
                "README.txt",
                "SHA256SUMS.txt",
                artifact_path,
                source_archive_path,
                *manifest["noticeReferences"],
            }
            if names != expected_names:
                fail("candidate archive contains missing or unreviewed payload paths")

            checksums = {}
            for line in candidate.read("SHA256SUMS.txt").decode("utf-8").splitlines():
                match = re.fullmatch(r"([0-9a-f]{64})  (.+)", line)
                if match is None or match.group(2) in checksums:
                    fail("candidate checksum list is malformed or contains duplicate paths")
                checksums[match.group(2)] = match.group(1)
            expected_checksum_paths = names - {"SHA256SUMS.txt"}
            if set(checksums) != expected_checksum_paths:
                fail("candidate checksum list does not cover every other payload member")
            for path, expected_hash in checksums.items():
                if sha256(candidate.read(path)) != expected_hash:
                    fail(f"candidate checksum mismatch for {path}")
            return manifest
    except (OSError, KeyError, TypeError, ValueError, json.JSONDecodeError, zipfile.BadZipFile) as error:
        raise ValueError(f"invalid runtime candidate archive: {error}") from error


def package_candidate(args: argparse.Namespace) -> pathlib.Path:
    artifact = args.artifact.resolve()
    source_bundle_path = args.source_bundle.resolve()
    if not artifact.is_file() or not source_bundle_path.is_file():
        fail("runtime artifact and corresponding-source archive must both exist")
    source_bundle_hash = sha256(source_bundle_path.read_bytes())
    with zipfile.ZipFile(source_bundle_path) as source_bundle:
        source_manifest = json.loads(source_bundle.read("source-manifest.json"))
    lock = json.loads(LOCK_PATH.read_text(encoding="utf-8"))
    source_package.verify_source_bundle(
        source_bundle_path,
        expected_artifact_sha256=sha256(artifact.read_bytes()),
        expected_target=source_manifest["artifact"]["target"],
        expected_lock=lock,
    )

    output = args.output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    notice_references = [f"notices/{path}" for path in NOTICE_PATHS]
    manifest = make_manifest(
        artifact=artifact,
        source_bundle_path=source_bundle_path,
        source_manifest=source_manifest,
        artifact_id=args.artifact_id,
        platform=args.platform,
        triple=args.triple,
        toolchain_name=args.toolchain_name,
        toolchain_version=args.toolchain_version,
        toolchain_sdk=args.toolchain_sdk,
        recipe_path=args.recipe,
        profile=args.profile,
        features=args.feature,
        flags=args.flag,
        configuration=args.configuration,
        notice_references=notice_references,
    )
    manifest_bytes = (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode("utf-8")
    payload: dict[str, bytes] = {
        manifest["artifact"]["path"]: artifact.read_bytes(),
        "artifact-manifest.json": manifest_bytes,
        SOURCE_BUNDLE_PATH: source_bundle_path.read_bytes(),
        "README.txt": (
            f"Flutter TinyASR immutable runtime candidate\n"
            f"Artifact: {args.artifact_id}\n"
            f"Target: {args.platform} / {args.triple}\n"
            f"TinyASR: {manifest['upstream']['commit']} / API {manifest['apiVersion']}\n"
            f"Runtime SHA-256: {manifest['artifact']['sha256']}\n"
            f"Corresponding source SHA-256: {source_bundle_hash}\n"
            "See artifact-manifest.json and notices/ for exact inputs and terms.\n"
        ).encode("utf-8"),
    }
    with zipfile.ZipFile(source_bundle_path) as source_bundle:
        for relative in NOTICE_PATHS:
            member = f"wrapper/{relative}"
            if member not in source_bundle.namelist():
                fail(f"corresponding-source archive is missing required notice {relative}")
            payload[f"notices/{relative}"] = source_bundle.read(member)
    checksums = "".join(
        f"{sha256(content)}  {path}\n" for path, content in sorted(payload.items())
    ).encode("utf-8")
    payload["SHA256SUMS.txt"] = checksums

    temporary = output.with_name(f".{output.name}.{os.getpid()}.tmp")
    try:
        with zipfile.ZipFile(
            temporary, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9
        ) as candidate:
            for path, content in sorted(payload.items()):
                info = zipfile.ZipInfo(path, date_time=(1980, 1, 1, 0, 0, 0))
                info.compress_type = zipfile.ZIP_DEFLATED
                info.create_system = 3
                info.external_attr = 0o100644 << 16
                candidate.writestr(info, content, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
        verify_candidate_archive(temporary, expected_platform=args.platform, expected_triple=args.triple)
        temporary.replace(output)
    finally:
        temporary.unlink(missing_ok=True)
    digest = sha256(output.read_bytes())
    output.with_suffix(output.suffix + ".sha256").write_text(f"{digest}\n", encoding="ascii")
    verify_candidate_sidecar(output)
    print(f"Packaged and verified {output} ({output.stat().st_size} bytes, SHA-256 {digest})")
    return output


def verify_candidate_sidecar(candidate_path: pathlib.Path) -> str:
    sidecar_path = candidate_path.with_suffix(candidate_path.suffix + ".sha256")
    try:
        sidecar_lines = sidecar_path.read_text(encoding="ascii").splitlines()
    except OSError as error:
        fail(f"candidate SHA-256 sidecar is missing or unreadable: {error}")
    if len(sidecar_lines) != 1 or not HEX_64.fullmatch(sidecar_lines[0]):
        fail("candidate SHA-256 sidecar is malformed")
    actual = sha256(candidate_path.read_bytes())
    if sidecar_lines[0] != actual:
        fail("candidate ZIP does not match its SHA-256 sidecar")
    return actual


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    package_parser = subparsers.add_parser("package", help="create and verify a candidate ZIP")
    package_parser.add_argument("--artifact", type=pathlib.Path, required=True)
    package_parser.add_argument("--source-bundle", type=pathlib.Path, required=True)
    package_parser.add_argument("--artifact-id", required=True)
    package_parser.add_argument("--platform", choices=("android", "ios", "macos", "windows", "linux", "web"), required=True)
    package_parser.add_argument("--triple", required=True)
    package_parser.add_argument("--toolchain-name", required=True)
    package_parser.add_argument("--toolchain-version", required=True)
    package_parser.add_argument("--toolchain-sdk")
    package_parser.add_argument("--recipe", required=True)
    package_parser.add_argument("--profile", default="release")
    package_parser.add_argument("--feature", action="append", default=["std", "c-api"])
    package_parser.add_argument("--flag", action="append", default=[])
    package_parser.add_argument("--configuration")
    package_parser.add_argument("--output", type=pathlib.Path, required=True)
    verify_parser = subparsers.add_parser("verify", help="verify an extracted candidate ZIP")
    verify_parser.add_argument("candidate", type=pathlib.Path)
    verify_parser.add_argument("--expected-platform")
    verify_parser.add_argument("--expected-triple")
    args = parser.parse_args()
    try:
        if args.command == "package":
            package_candidate(args)
        else:
            sidecar_digest = verify_candidate_sidecar(args.candidate.resolve())
            manifest = verify_candidate_archive(
                args.candidate.resolve(),
                expected_platform=args.expected_platform,
                expected_triple=args.expected_triple,
            )
            print(
                f"Verified {manifest['artifactId']}: "
                f"{manifest['target']['platform']} / {manifest['target']['triple']} "
                f"(candidate SHA-256 {sidecar_digest})"
            )
    except (OSError, subprocess.CalledProcessError, KeyError, TypeError, ValueError, zipfile.BadZipFile) as error:
        print(f"Runtime candidate packaging failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
