#!/usr/bin/env python3
"""Offline regression tests for the pinned-source validator."""

from __future__ import annotations

import copy
import hashlib
import json
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from check_upstream_lock import _is_repository_uri, _is_safe_repo_path, validate


class UpstreamLockTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.source = self.root / "tinyasr"
        self.source.mkdir()
        files = {
            "Cargo.toml": """[package]
name = "tinyasr"
version = "0.1.0"
edition = "2024"
license = "GPL-3.0-or-later"
license-file = "LICENSE"

[lib]
crate-type = ["rlib", "staticlib"]

[features]
default = ["std"]
std = []
c-api = []

[dependencies]
""",
            "include/tinyasr.h": "#include <stdint.h>\nuint32_t tinyasr_version(void);\n",
            "src/lib.rs": "pub fn version() -> u32 {\n    10\n}\n",
            "src/ffi.rs": "pub extern \"C\" fn tinyasr_version() -> u32 { crate::version() }\n",
        }
        for relative, content in files.items():
            path = self.source / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content, encoding="utf-8")

        subprocess.run(
            ["git", "init", "--object-format=sha1", str(self.source)],
            check=True,
            capture_output=True,
        )
        subprocess.run(
            [
                "git",
                "-C",
                str(self.source),
                "remote",
                "add",
                "origin",
                "https://github.com/dkaraush/tinyasr.git",
            ],
            check=True,
            capture_output=True,
        )
        subprocess.run(["git", "-C", str(self.source), "add", "."], check=True, capture_output=True)
        subprocess.run(
            [
                "git", "-C", str(self.source),
                "-c", "user.name=Lock Test", "-c", "user.email=lock-test@example.invalid",
                "commit", "-m", "test fixture",
            ],
            check=True,
            capture_output=True,
        )
        commit = subprocess.check_output(
            ["git", "-C", str(self.source), "rev-parse", "HEAD"], text=True
        ).strip()
        source_files = []
        for relative in files:
            blob_sha = subprocess.check_output(
                ["git", "-C", str(self.source), "rev-parse", f"{commit}:{relative}"],
                text=True,
            ).strip()
            source_files.append(
                {
                    "path": relative,
                    "gitBlobSha1": blob_sha,
                    "sha256": hashlib.sha256((self.source / relative).read_bytes()).hexdigest(),
                }
            )
        self.lock_path = self.root / "tinyasr.lock.json"
        self.lock = {
            "schemaVersion": 1,
            "repository": "https://github.com/dkaraush/tinyasr",
            "commit": commit,
            "runtime": {
                "crateName": "tinyasr",
                "crateVersion": "0.1.0",
                "edition": "2024",
                "license": "GPL-3.0-or-later",
                "licenseFile": "LICENSE",
                "cApiVersion": 10,
                "cApiVersionSymbol": "tinyasr_version",
                "crateTypes": ["rlib", "staticlib"],
                "defaultFeatures": ["std"],
                "availableFeatures": ["std", "c-api"],
                "cargoLockPresent": False,
                "declaredDependencies": [],
            },
            "sourceFiles": source_files,
            "localPatches": [],
        }
        self.write_lock()

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def write_lock(self) -> None:
        self.lock_path.write_text(json.dumps(self.lock), encoding="utf-8")

    def artifact_manifest(self, runtime_commit: str) -> dict[str, object]:
        wrapper_files = [
            {"path": "lib/src.dart", "sha256": "a" * 64},
            {"path": "lib/api.dart", "sha256": "b" * 64},
        ]
        wrapper_digest = hashlib.sha256(
            b"lib/api.dart\0" + b"b" * 64 + b"\n"
            + b"lib/src.dart\0" + b"a" * 64 + b"\n"
        ).hexdigest()
        return {
            "schemaVersion": 1,
            "artifactId": "test-linux-x64",
            "artifactKind": "native-library",
            "upstream": {
                "repository": self.lock["repository"],
                "commit": runtime_commit,
                "apiVersion": 10,
            },
            "wrapper": {
                "repository": "https://github.com/mirzawho/flutter_tinyasr",
                "commit": "1" * 64,
                "sourceSha256": wrapper_digest,
            },
            "buildRecipe": {"path": "native/build.sh", "sha256": "b" * 64},
            "apiVersion": 10,
            "target": {"platform": "linux", "triple": "x86_64-unknown-linux-gnu"},
            "toolchain": {"name": "Rust", "version": "1.0.0"},
            "build": {"profile": "release", "features": ["std", "c-api"], "flags": []},
            "artifact": {
                "path": "runtime/libtinyasr.so",
                "sha256": "c" * 64,
                "sizeBytes": 1,
            },
            "correspondingSource": [
                {
                    "repository": "https://github.com/dkaraush/tinyasr",
                    "commit": runtime_commit,
                    "archivePath": "corresponding-source/tinyasr.zip",
                    "archiveSha256": "e" * 64,
                    "files": [{"path": "src/lib.rs", "sha256": "d" * 64}],
                },
                {
                    "repository": "https://github.com/mirzawho/flutter_tinyasr",
                    "commit": "1" * 64,
                    "archivePath": "corresponding-source/tinyasr.zip",
                    "archiveSha256": "e" * 64,
                    "files": wrapper_files,
                }
            ],
            "noticeReferences": ["LICENSE"],
        }

    def test_pinned_source_fixture_passes(self) -> None:
        self.assertEqual(validate(self.lock_path, self.source), [])

    def test_api_mismatch_fails_with_actionable_message(self) -> None:
        self.lock["runtime"]["cApiVersion"] = 11
        self.write_lock()
        errors = validate(self.lock_path, self.source)
        self.assertTrue(any("Rust runtime API mismatch" in error for error in errors), errors)

    def test_license_file_mismatch_fails_with_actionable_message(self) -> None:
        self.lock["runtime"]["licenseFile"] = "COPYING"
        self.write_lock()
        errors = validate(self.lock_path, self.source)
        self.assertTrue(any("Cargo license file mismatch" in error for error in errors), errors)

    def test_changed_header_fails_checksum_check(self) -> None:
        header = self.source / "include/tinyasr.h"
        header.write_text("uint32_t unexpected_version(void);\n", encoding="utf-8")
        errors = validate(self.lock_path, self.source)
        self.assertTrue(any("tracked changes" in error for error in errors), errors)

    def test_inventory_path_must_exist_in_pinned_tree(self) -> None:
        untracked = self.source / "src/untracked.rs"
        untracked.write_text("pub fn not_pinned() {}\n", encoding="utf-8")
        blob_sha = subprocess.check_output(
            ["git", "-C", str(self.source), "hash-object", str(untracked)], text=True
        ).strip()
        self.lock["sourceFiles"].append(
            {
                "path": "src/untracked.rs",
                "gitBlobSha1": blob_sha,
                "sha256": hashlib.sha256(untracked.read_bytes()).hexdigest(),
            }
        )
        self.write_lock()
        errors = validate(self.lock_path, self.source)
        self.assertTrue(
            any(
                "not present in the pinned Git tree: src/untracked.rs" in error
                for error in errors
            ),
            errors,
        )

    def test_locked_sha256_must_match_pinned_blob(self) -> None:
        self.lock["sourceFiles"][0]["sha256"] = "0" * 64
        self.write_lock()
        errors = validate(self.lock_path, self.source)
        self.assertTrue(any("SHA-256 mismatch for Cargo.toml" in error for error in errors), errors)

    def test_locked_git_blob_id_must_match_pinned_tree(self) -> None:
        self.lock["sourceFiles"][0]["gitBlobSha1"] = "0" * 40
        self.write_lock()
        errors = validate(self.lock_path, self.source)
        self.assertTrue(
            any("Git blob SHA-1 mismatch for Cargo.toml" in error for error in errors), errors
        )

    def test_lock_rejects_windows_absolute_and_traversal_paths(self) -> None:
        entry = self.lock["sourceFiles"][0]
        unsafe_paths = (
            r"C:\outside.toml",
            r"C:outside.toml",
            r"\rooted\outside.toml",
            r"\\server\share\outside.toml",
            r"..\outside.toml",
        )
        for unsafe_path in unsafe_paths:
            with self.subTest(path=unsafe_path):
                entry["path"] = unsafe_path
                self.write_lock()
                errors = validate(self.lock_path)
                self.assertTrue(
                    any("unsafe or missing source file path" in error for error in errors),
                    errors,
                )
        entry["path"] = "Cargo.toml"
        self.write_lock()

    def test_patch_rejects_windows_absolute_and_traversal_paths(self) -> None:
        unsafe_paths = (
            r"C:\runner-secret",
            r"\\server\share\secret",
            r"..\outside",
        )
        for unsafe_path in unsafe_paths:
            with self.subTest(path=unsafe_path):
                self.lock["localPatches"] = [{"path": unsafe_path, "sha256": "a" * 64}]
                self.write_lock()
                errors = validate(self.lock_path)
                self.assertTrue(
                    any("unsafe or missing local patch path" in error for error in errors),
                    errors,
                )
        self.lock["localPatches"] = []
        self.write_lock()

    def test_valid_artifact_identity_passes(self) -> None:
        manifest_path = self.root / "artifact.json"
        manifest_path.write_text(
            json.dumps(self.artifact_manifest(self.lock["commit"])), encoding="utf-8"
        )
        errors = validate(self.lock_path, artifact_manifest_path=manifest_path)
        self.assertEqual(errors, [])

    def test_mismatched_artifact_identity_fails(self) -> None:
        manifest_path = self.root / "artifact.json"
        manifest_path.write_text(
            json.dumps(self.artifact_manifest("0" * 40)), encoding="utf-8"
        )
        errors = validate(self.lock_path, artifact_manifest_path=manifest_path)
        self.assertTrue(
            any("artifact upstream commit does not match" in error for error in errors),
            errors,
        )

    def test_artifact_requires_wrapper_repository_uri(self) -> None:
        manifest = self.artifact_manifest(self.lock["commit"])
        del manifest["wrapper"]["repository"]
        manifest_path = self.root / "artifact.json"
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        errors = validate(self.lock_path, artifact_manifest_path=manifest_path)
        self.assertTrue(
            any("wrapper repository URI" in error for error in errors), errors
        )

    def test_artifact_requires_complete_corresponding_source(self) -> None:
        manifest = self.artifact_manifest(self.lock["commit"])
        manifest["correspondingSource"] = [{}]
        manifest_path = self.root / "artifact.json"
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        errors = validate(self.lock_path, artifact_manifest_path=manifest_path)
        self.assertTrue(any("correspondingSource[0]" in error for error in errors), errors)

    def test_artifact_requires_c_api_feature(self) -> None:
        manifest = self.artifact_manifest(self.lock["commit"])
        manifest["build"]["features"] = ["std"]
        manifest_path = self.root / "artifact.json"
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        errors = validate(self.lock_path, artifact_manifest_path=manifest_path)
        self.assertTrue(any("must include c-api" in error for error in errors), errors)

    def test_artifact_rejects_unknown_build_feature(self) -> None:
        manifest = self.artifact_manifest(self.lock["commit"])
        manifest["build"]["features"] = ["std", "c-api", "imaginary"]
        manifest_path = self.root / "artifact.json"
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        errors = validate(self.lock_path, artifact_manifest_path=manifest_path)
        self.assertTrue(
            any("features absent from tinyasr.lock.json" in error for error in errors), errors
        )

    def test_artifact_native_library_cannot_target_web(self) -> None:
        manifest = self.artifact_manifest(self.lock["commit"])
        manifest["target"]["platform"] = "web"
        manifest_path = self.root / "artifact.json"
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        errors = validate(self.lock_path, artifact_manifest_path=manifest_path)
        self.assertTrue(
            any("native-library artifacts cannot target web" in error for error in errors), errors
        )

    def test_artifact_wasm_must_target_web(self) -> None:
        manifest = self.artifact_manifest(self.lock["commit"])
        manifest["artifactKind"] = "wasm-module"
        manifest_path = self.root / "artifact.json"
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        errors = validate(self.lock_path, artifact_manifest_path=manifest_path)
        self.assertTrue(
            any("wasm-module artifacts must target web" in error for error in errors), errors
        )

    def test_artifact_rejects_schema_invalid_values(self) -> None:
        valid = self.artifact_manifest(self.lock["commit"])
        invalid_manifests = []

        empty_id = copy.deepcopy(valid)
        empty_id["artifactId"] = ""
        invalid_manifests.append(("artifactId", empty_id))

        boolean_schema = copy.deepcopy(valid)
        boolean_schema["schemaVersion"] = True
        invalid_manifests.append(("schemaVersion", boolean_schema))

        boolean_size = copy.deepcopy(valid)
        boolean_size["artifact"]["sizeBytes"] = True
        invalid_manifests.append(("sizeBytes", boolean_size))

        unknown_property = copy.deepcopy(valid)
        unknown_property["unknown"] = "value"
        invalid_manifests.append(("unsupported fields", unknown_property))

        invalid_sdk = copy.deepcopy(valid)
        invalid_sdk["toolchain"]["sdk"] = 123
        invalid_manifests.append(("toolchain.sdk", invalid_sdk))

        invalid_configuration = copy.deepcopy(valid)
        invalid_configuration["build"]["configuration"] = False
        invalid_manifests.append(("build.configuration", invalid_configuration))

        manifest_path = self.root / "artifact.json"
        for expected_message, manifest in invalid_manifests:
            with self.subTest(expected=expected_message):
                manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
                errors = validate(self.lock_path, artifact_manifest_path=manifest_path)
                self.assertTrue(any(expected_message in error for error in errors), errors)

    def test_artifact_schema_patterns_match_validator_path_and_uri_rules(self) -> None:
        repository_root = Path(__file__).resolve().parents[1]
        schema = json.loads(
            (repository_root / "native/upstream/artifact-manifest.schema.json").read_text(
                encoding="utf-8"
            )
        )
        path_pattern = schema["$defs"]["repoRelativePath"]["pattern"]
        uri_pattern = schema["$defs"]["repositoryUri"]["pattern"]

        paths = (
            "scripts/check.py",
            "native/upstream/file",
            "../outside",
            r"C:\outside",
            ".",
            "a//b",
        )
        for path in paths:
            with self.subTest(path=path):
                self.assertEqual(bool(re.fullmatch(path_pattern, path)), _is_safe_repo_path(path))

        for uri in (
            "https://github.com/mirzawho/flutter_tinyasr",
            "http://example.test/tinyasr",
            "https://github.com",
            "https://host?query/repo",
            "https://host#fragment/repo",
            "https://user:token@host/repo",
            "https://host/repo?token=secret",
            "https://host/repo#fragment",
            "file:///tmp/source",
            "https://example.test/has space",
        ):
            with self.subTest(uri=uri):
                self.assertEqual(bool(re.fullmatch(uri_pattern, uri)), _is_repository_uri(uri))

        lock = json.loads((repository_root / "native/upstream/tinyasr.lock.json").read_text())
        self.assertEqual(
            schema["properties"]["build"]["properties"]["features"]["items"]["enum"],
            lock["runtime"]["availableFeatures"],
        )
        self.assertEqual(
            schema["properties"]["build"]["properties"]["features"]["contains"]["const"],
            "c-api",
        )

        control_paths = ("line\nbreak", "nul\0byte", "delete\x7fbyte")
        for path in control_paths:
            with self.subTest(path=path):
                self.assertEqual(bool(re.fullmatch(path_pattern, path)), _is_safe_repo_path(path))

    def test_artifact_requires_pinned_upstream_and_wrapper_source_identities(self) -> None:
        manifest = self.artifact_manifest(self.lock["commit"])
        manifest["correspondingSource"] = [manifest["correspondingSource"][1]]
        manifest_path = self.root / "artifact.json"
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        errors = validate(self.lock_path, artifact_manifest_path=manifest_path)
        self.assertTrue(
            any("pinned upstream repository and commit" in error for error in errors), errors
        )

    def test_artifact_requires_matching_wrapper_source_identity(self) -> None:
        manifest = self.artifact_manifest(self.lock["commit"])
        manifest["correspondingSource"][1]["commit"] = "2" * 64
        manifest_path = self.root / "artifact.json"
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        errors = validate(self.lock_path, artifact_manifest_path=manifest_path)
        self.assertTrue(
            any("declared wrapper repository and commit" in error for error in errors), errors
        )

    def test_wrapper_digest_must_match_canonical_file_inventory(self) -> None:
        manifest = self.artifact_manifest(self.lock["commit"])
        manifest["wrapper"]["sourceSha256"] = "f" * 64
        manifest_path = self.root / "artifact.json"
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        errors = validate(self.lock_path, artifact_manifest_path=manifest_path)
        self.assertTrue(
            any("canonical wrapper file inventory" in error for error in errors), errors
        )

    def test_cli_rejects_mismatched_artifact_identity(self) -> None:
        manifest_path = self.root / "artifact.json"
        manifest_path.write_text(
            json.dumps(self.artifact_manifest("0" * 40)), encoding="utf-8"
        )
        script = Path(__file__).with_name("check_upstream_lock.py")
        result = subprocess.run(
            [
                sys.executable,
                str(script),
                "--lock",
                str(self.lock_path),
                "--artifact-manifest",
                str(manifest_path),
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("ERROR: artifact upstream commit does not match", result.stderr)


if __name__ == "__main__":
    unittest.main()
