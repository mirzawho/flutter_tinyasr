#!/usr/bin/env python3
"""Package and verify the source inputs for a TinyASR runtime artifact."""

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
import zipfile


ROOT = pathlib.Path(__file__).resolve().parents[1]
LOCK_PATH = ROOT / "native/upstream/tinyasr.lock.json"
COMMON_FILES = (
    "LICENSE",
    "LICENSING.md",
    "THIRD_PARTY_NOTICES.md",
    "LICENSES/GPL-3.0-or-later.txt",
    "LICENSES/MPL-2.0.txt",
    "LICENSES/TinyASR-App-Store-Exception.md",
    "native/upstream/README.md",
    "native/upstream/NOTICE.md",
    "native/upstream/rust-dependencies.json",
    "native/upstream/tinyasr.lock.json",
    "native/upstream/patches/0001-mmla-output-offset-debug-underflow.patch",
    "native/upstream/patches/0002-compressed-audio-decoder.patch",
    "scripts/apply_upstream_patches.py",
    "scripts/check_upstream_lock.py",
    "web/runtime/NOTICE.md",
)
TARGET_FILES = {
    "web": (
        "scripts/build_web_candidate.sh",
        "scripts/generate_web_asset_manifest.py",
        "scripts/check_web_assets.py",
        "scripts/package_web_candidate.sh",
        "scripts/package_tinyasr_corresponding_source.py",
        "web/workers/tinyasr_worker.js",
        "web/runtime/NOTICE.md",
    ),
    "macos-arm64": (
        "scripts/build_macos_candidate.sh",
        "scripts/package_tinyasr_corresponding_source.py",
        "hook/build.dart",
        "ffigen.yaml",
        "scripts/generate_native_bindings.py",
        "lib/src/runtime/native/tinyasr_bindings_generated.dart",
    ),
    "linux-x86_64": (
        "scripts/build_linux_candidate.sh",
        "scripts/package_tinyasr_corresponding_source.py",
        "hook/build.dart",
        "ffigen.yaml",
        "scripts/generate_native_bindings.py",
        "lib/src/runtime/native/tinyasr_bindings_generated.dart",
    ),
    "windows-x64": (
        "scripts/build_windows_candidate.ps1",
        "scripts/package_tinyasr_corresponding_source.py",
        "hook/build.dart",
        "ffigen.yaml",
        "native/windows/dll_entry.c",
        "native/windows/tinyasr.exports.def",
        "scripts/generate_native_bindings.py",
        "lib/src/runtime/native/tinyasr_bindings_generated.dart",
    ),
}
LICENSE_FILES = (
    "LICENSES/GPL-3.0-or-later.txt",
    "LICENSES/TinyASR-App-Store-Exception.md",
    "LICENSES/SILERO-VAD-MIT.txt",
    "LICENSES/FLUTTER-BSD-3-CLAUSE.txt",
    "web/runtime/TINYASR-LICENSE.txt",
)
UPSTREAM_SOURCE_PATHS = (
    "Cargo.toml",
    "LICENSE",
    "README.md",
    "include",
    "src",
    "web/build.sh",
    "web/wasm",
)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def rust_crate_sources() -> dict[str, bytes]:
    inventory_path = ROOT / "native/upstream/rust-dependencies.json"
    inventory = json.loads(inventory_path.read_text(encoding="utf-8"))
    packages = inventory.get("packages")
    if not isinstance(packages, list) or not packages:
        fail("Rust dependency inventory has no package entries")
    cargo_home = pathlib.Path(
        os.environ.get("CARGO_HOME", str(pathlib.Path.home() / ".cargo"))
    )
    result: dict[str, bytes] = {}
    for package in packages:
        if not isinstance(package, dict):
            fail("Rust dependency inventory contains a malformed package")
        name = package.get("name")
        version = package.get("version")
        expected = package.get("checksum")
        if (
            not isinstance(name, str)
            or not re.fullmatch(r"[A-Za-z0-9_-]+", name)
            or not isinstance(version, str)
            or not re.fullmatch(r"[A-Za-z0-9.+_-]+", version)
            or not isinstance(expected, str)
            or not re.fullmatch(r"[0-9a-f]{64}", expected)
        ):
            fail("Rust dependency inventory contains an unsafe identity or checksum")
        archive_name = f"{name}-{version}.crate"
        matches = list((cargo_home / "registry/cache").glob(f"*/{archive_name}"))
        if len(matches) != 1:
            fail(f"exact crates.io source archive is missing or ambiguous: {archive_name}")
        contents = matches[0].read_bytes()
        if sha256(contents) != expected:
            fail(f"crates.io source archive checksum mismatch: {archive_name}")
        result[f"third-party/crates.io/{archive_name}"] = contents
    return result


def fail(message: str) -> None:
    raise ValueError(message)


def _safe_member(path: str) -> str:
    candidate = pathlib.PurePosixPath(path)
    if candidate.is_absolute() or ".." in candidate.parts or not candidate.parts:
        fail(f"unsafe source bundle path: {path}")
    return candidate.as_posix()


def _run_upstream_lock_check(source_dir: pathlib.Path) -> None:
    command = [
        sys.executable,
        str(ROOT / "scripts/check_upstream_lock.py"),
        "--source-dir",
        str(source_dir),
    ]
    subprocess.run(command, cwd=ROOT, check=True)


def make_source_manifest(
    *,
    target: str,
    artifact_path: str,
    artifact_bytes: bytes,
    upstream_tar_path: str,
    upstream_tar: bytes,
    lock: dict[str, object],
    wrapper_files: dict[str, bytes],
    recipe_path: str,
    crate_sources: dict[str, bytes],
) -> dict[str, object]:
    recipe_bytes = wrapper_files[recipe_path]
    return {
        "schemaVersion": 1,
        "artifact": {
            "path": artifact_path,
            "target": target,
            "sha256": sha256(artifact_bytes),
            "sizeBytes": len(artifact_bytes),
            "license": "GPL-3.0-or-later",
        },
        "upstream": {
            "repository": lock["repository"],
            "commit": lock["commit"],
            "cApiVersion": lock["runtime"]["cApiVersion"],
            "sourceArchivePath": upstream_tar_path,
            "sourceArchiveSha256": sha256(upstream_tar),
            "sourceArchivePaths": list(UPSTREAM_SOURCE_PATHS),
            "sourceFiles": lock["sourceFiles"],
            "patchInventory": lock["localPatches"],
        },
        "buildRecipe": {
            "path": recipe_path,
            "sha256": sha256(recipe_bytes),
        },
        "wrapperFiles": [
            {"path": path, "sha256": sha256(content)}
            for path, content in sorted(wrapper_files.items())
        ],
        "rustCrateSources": [
            {"path": path, "sha256": sha256(content)}
            for path, content in sorted(crate_sources.items())
        ],
        "licenseFiles": list(LICENSE_FILES),
    }


def verify_source_bundle(
    bundle_path: pathlib.Path,
    *,
    expected_artifact_sha256: str,
    expected_target: str,
    expected_lock: dict[str, object],
) -> dict[str, object]:
    try:
        with zipfile.ZipFile(bundle_path) as bundle:
            member_names = bundle.namelist()
            names = set(member_names)
            if len(member_names) != len(names):
                fail("source bundle contains duplicate archive paths")
            if "source-manifest.json" not in names:
                fail("source bundle is missing source-manifest.json")
            manifest = json.loads(bundle.read("source-manifest.json"))
            artifact = manifest["artifact"]
            if artifact["sha256"] != expected_artifact_sha256:
                fail("source bundle artifact SHA-256 does not match the packaged runtime")
            if artifact["target"] != expected_target:
                fail("source bundle target does not match the packaged runtime")
            upstream = manifest["upstream"]
            if upstream["repository"] != expected_lock["repository"]:
                fail("source bundle upstream repository differs from the lock")
            if upstream["commit"] != expected_lock["commit"]:
                fail("source bundle upstream commit differs from the lock")
            if upstream["cApiVersion"] != expected_lock["runtime"]["cApiVersion"]:
                fail("source bundle C API differs from the lock")
            if upstream["sourceArchivePaths"] != list(UPSTREAM_SOURCE_PATHS):
                fail("source bundle upstream path inventory differs from the runtime source contract")
            if upstream["sourceFiles"] != expected_lock["sourceFiles"]:
                fail("source bundle checksum inventory differs from the lock")
            if upstream["patchInventory"] != expected_lock["localPatches"]:
                fail("source bundle patch inventory differs from the lock")

            archive_path = _safe_member(upstream["sourceArchivePath"])
            if archive_path not in names:
                fail("source bundle is missing the complete upstream source archive")
            upstream_tar = bundle.read(archive_path)
            if sha256(upstream_tar) != upstream["sourceArchiveSha256"]:
                fail("upstream source archive SHA-256 mismatch")
            with tarfile.open(fileobj=io.BytesIO(upstream_tar), mode="r:") as archive:
                members = {
                    member.name.removeprefix("tinyasr/"): archive.extractfile(member).read()
                    for member in archive.getmembers()
                    if member.isfile() and member.name.startswith("tinyasr/")
                }
            for path in members:
                allowed = any(
                    path == source_path
                    or source_path.endswith("/") and path.startswith(source_path)
                    or not source_path.endswith("/") and path.startswith(f"{source_path}/")
                    for source_path in UPSTREAM_SOURCE_PATHS
                )
                if not allowed:
                    fail(f"upstream source archive contains an unlisted path: {path}")
            for source_file in expected_lock["sourceFiles"]:
                path = source_file["path"]
                content = members.get(path)
                if content is None or sha256(content) != source_file["sha256"]:
                    fail(f"upstream source archive is missing or mismatches {path}")
            required_upstream = {
                "Cargo.toml",
                "LICENSE",
                "include/tinyasr.h",
                "src/lib.rs",
                "web/build.sh",
                "web/wasm/Cargo.toml",
                "web/wasm/src/lib.rs",
            }
            if not required_upstream.issubset(members):
                fail("upstream archive does not contain the complete runtime source")
            if any(path.startswith(("models/", "train/", "checkpoints/")) for path in members):
                fail("source archive must not include model weights or training data")

            wrapper_files = manifest["wrapperFiles"]
            for item in wrapper_files:
                path = _safe_member(item["path"])
                member_path = f"wrapper/{path}"
                if member_path not in names:
                    fail(f"source bundle is missing wrapper source {path}")
                if sha256(bundle.read(member_path)) != item["sha256"]:
                    fail(f"wrapper source checksum mismatch: {path}")
            wrapper_paths = {item["path"] for item in wrapper_files}
            expected_wrapper_paths = set(
                dict.fromkeys(
                    (*COMMON_FILES, *TARGET_FILES[expected_target], *LICENSE_FILES)
                )
            )
            if wrapper_paths != expected_wrapper_paths:
                fail("source bundle wrapper inventory is incomplete or contains unreviewed files")
            crate_sources = manifest.get("rustCrateSources")
            if not isinstance(crate_sources, list):
                fail("source bundle is missing the Rust crate source inventory")
            crate_source_checksums: dict[str, str] = {}
            for item in crate_sources:
                if not isinstance(item, dict):
                    fail("source bundle has a malformed Rust crate source record")
                path = _safe_member(item.get("path", ""))
                checksum = item.get("sha256")
                if not isinstance(checksum, str) or not re.fullmatch(r"[0-9a-f]{64}", checksum):
                    fail("source bundle has an invalid Rust crate source checksum")
                if path in crate_source_checksums:
                    fail("source bundle has duplicate Rust crate source records")
                if path not in names or sha256(bundle.read(path)) != checksum:
                    fail(f"source bundle is missing or mismatches Rust crate source {path}")
                crate_source_checksums[path] = checksum
            inventory_path = "wrapper/native/upstream/rust-dependencies.json"
            inventory = json.loads(bundle.read(inventory_path))
            expected_crate_checksums = {
                "third-party/crates.io/{}-{}.crate".format(item["name"], item["version"]): item["checksum"]
                for item in inventory["packages"]
            }
            if crate_source_checksums != expected_crate_checksums:
                fail("source bundle Rust crate archives differ from the dependency inventory")
            expected_bundle_paths = {
                "README.txt",
                "source-manifest.json",
                archive_path,
                *(f"wrapper/{path}" for path in expected_wrapper_paths),
                *expected_crate_checksums.keys(),
            }
            if names != expected_bundle_paths:
                fail("source bundle archive contains missing or unreviewed paths")
            patch_paths = {item["path"] for item in expected_lock["localPatches"]}
            if not patch_paths.issubset(wrapper_paths):
                fail("source bundle is missing a required local patch")
            for patch in expected_lock["localPatches"]:
                patch_path = f"wrapper/{_safe_member(patch['path'])}"
                if sha256(bundle.read(patch_path)) != patch["sha256"]:
                    fail(f"source bundle local patch checksum mismatch: {patch['path']}")
            license_record = next(
                item for item in expected_lock["sourceFiles"] if item["path"] == "LICENSE"
            )
            for path in ("LICENSES/GPL-3.0-or-later.txt", "web/runtime/TINYASR-LICENSE.txt"):
                member_path = f"wrapper/{path}"
                if member_path not in names or sha256(bundle.read(member_path)) != license_record["sha256"]:
                    fail(f"source bundle GPL license text is missing or mismatched: {path}")
            required_notices = {
                "LICENSING.md",
                "THIRD_PARTY_NOTICES.md",
                "native/upstream/NOTICE.md",
                *LICENSE_FILES,
            }
            if expected_target == "web":
                required_notices.add("web/runtime/NOTICE.md")
            if not required_notices.issubset(wrapper_paths):
                fail("source bundle is missing a required license or notice file")
            if manifest["licenseFiles"] != list(LICENSE_FILES):
                fail("source bundle license-file inventory differs from the package contract")
            recipe_path = manifest["buildRecipe"]["path"]
            if recipe_path != TARGET_FILES[expected_target][0]:
                fail("source bundle build recipe does not match its target")
            if recipe_path not in wrapper_paths:
                fail("source bundle is missing its build recipe")
            recipe_member = f"wrapper/{_safe_member(recipe_path)}"
            if sha256(bundle.read(recipe_member)) != manifest["buildRecipe"]["sha256"]:
                fail("source bundle build recipe checksum mismatch")
            return manifest
    except (OSError, KeyError, TypeError, json.JSONDecodeError, zipfile.BadZipFile, tarfile.TarError) as error:
        raise ValueError(f"invalid TinyASR corresponding-source bundle: {error}") from error


def package_source_bundle(
    *,
    source_dir: pathlib.Path,
    artifact_path: pathlib.Path,
    target: str,
    output_path: pathlib.Path,
) -> None:
    if target not in TARGET_FILES:
        fail(f"unsupported target recipe: {target}")
    lock = json.loads(LOCK_PATH.read_text(encoding="utf-8"))
    _run_upstream_lock_check(source_dir)
    recipe_path = TARGET_FILES[target][0]
    wrapper_paths = tuple(dict.fromkeys((*COMMON_FILES, *TARGET_FILES[target], *LICENSE_FILES)))
    missing = [path for path in wrapper_paths if not (ROOT / path).is_file()]
    if missing:
        fail(f"required wrapper source is missing: {', '.join(missing)}")
    wrapper_tree = subprocess.check_output(
        ["git", "-C", str(ROOT), "write-tree"], text=True
    ).strip()
    wrapper_files = {
        relative: subprocess.check_output(
            ["git", "-C", str(ROOT), "cat-file", "blob", f"{wrapper_tree}:{relative}"]
        )
        for relative in wrapper_paths
    }
    crate_sources = rust_crate_sources()
    artifact_bytes = artifact_path.read_bytes()
    upstream_commit = str(lock["commit"])
    upstream_archive_path = f"upstream/tinyasr-{upstream_commit}.tar"
    upstream_tar = subprocess.check_output(
        [
            "git",
            "-c",
            "core.autocrlf=false",
            "-C",
            str(source_dir),
            "archive",
            "--format=tar",
            f"--prefix=tinyasr/",
            upstream_commit,
            *UPSTREAM_SOURCE_PATHS,
        ]
    )
    manifest = make_source_manifest(
        target=target,
        artifact_path=artifact_path.relative_to(ROOT).as_posix(),
        artifact_bytes=artifact_bytes,
        upstream_tar_path=upstream_archive_path,
        upstream_tar=upstream_tar,
        lock=lock,
        wrapper_files=wrapper_files,
        recipe_path=recipe_path,
        crate_sources=crate_sources,
    )
    readme = (
        "TinyASR Corresponding Source\n"
        "=============================\n\n"
        f"This bundle contains the complete TinyASR runtime source at {upstream_commit},\n"
        "including its checked-in Web build inputs, the exact local patches,\n"
        "all locked crates.io source archives, the\n"
        "target-specific build recipe, wrapper source checksums,\n"
        "and applicable license/notice files. `source-manifest.json` binds these\n"
        "inputs to the runtime artifact SHA-256.\n\n"
        "Model weights, training data, and unrelated upstream tools are separate\n"
        "inputs and are not embedded in this runtime source bundle.\n\n"
        "The archived source is under `upstream/`. Project files are under\n"
        "`wrapper/`. A fresh upstream checkout at the pinned commit is needed by\n"
        "the existing build validator; see `wrapper/native/upstream/README.md`\n"
        "for the exact fetch, verification, patch and build commands. General\n"
        "consumer apps do not need Rust or Cargo.\n"
    ).encode("utf-8")
    output_path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(output_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as bundle:
        entries = {
            upstream_archive_path: upstream_tar,
            "README.txt": readme,
            "source-manifest.json": (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode("utf-8"),
            **{f"wrapper/{path}": content for path, content in wrapper_files.items()},
            **crate_sources,
        }
        for name, content in sorted(entries.items()):
            info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            bundle.writestr(info, content, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    verify_source_bundle(
        output_path,
        expected_artifact_sha256=sha256(artifact_bytes),
        expected_target=target,
        expected_lock=lock,
    )
    print(
        f"Packaged {target} corresponding source for {artifact_path}: "
        f"{sha256(output_path.read_bytes())} ({output_path.stat().st_size} bytes)"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-dir", type=pathlib.Path, required=True)
    parser.add_argument("--artifact", type=pathlib.Path, required=True)
    parser.add_argument("--target", choices=sorted(TARGET_FILES), required=True)
    parser.add_argument("--output", type=pathlib.Path, required=True)
    args = parser.parse_args()
    artifact = args.artifact if args.artifact.is_absolute() else ROOT / args.artifact
    output = args.output if args.output.is_absolute() else ROOT / args.output
    try:
        package_source_bundle(
            source_dir=args.source_dir.resolve(),
            artifact_path=artifact.resolve(),
            target=args.target,
            output_path=output.resolve(),
        )
    except (OSError, subprocess.CalledProcessError, ValueError) as error:
        print(f"TinyASR source packaging failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
