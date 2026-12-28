#!/usr/bin/env python3
"""Offline regression tests for the pinned-source validator."""

from __future__ import annotations

import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from check_upstream_lock import validate


class UpstreamLockTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.source = self.root / "tinyasr"
        self.source.mkdir()
        files = {
            "Cargo.toml": """[package]\nname = \"tinyasr\"\nversion = \"0.1.0\"\nedition = \"2024\"\nlicense = \"GPL-3.0-or-later\"\n\n[lib]\ncrate-type = [\"rlib\", \"staticlib\"]\n\n[features]\ndefault = [\"std\"]\nstd = []\nc-api = []\n\n[dependencies]\n""",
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
            ["git", "-C", str(self.source), "remote", "add", "origin", "https://github.com/dkaraush/tinyasr.git"],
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
            source_files.append(
                {
                    "path": relative,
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
                "commit": "1" * 40,
                "sourceSha256": "a" * 64,
            },
            "buildRecipe": {"path": "native/build.sh", "sha256": "b" * 64},
            "apiVersion": 10,
            "target": {"platform": "linux", "triple": "x86_64-unknown-linux-gnu"},
            "toolchain": {"name": "Rust", "version": "1.0.0"},
            "build": {"profile": "release", "features": ["std", "c-api"], "flags": []},
            "artifact": {"sha256": "c" * 64, "sizeBytes": 1},
            "correspondingSource": [
                {
                    "repository": "https://github.com/dkaraush/tinyasr",
                    "commit": runtime_commit,
                    "paths": ["src/lib.rs"],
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

    def test_changed_header_fails_checksum_check(self) -> None:
        header = self.source / "include/tinyasr.h"
        header.write_text("uint32_t unexpected_version(void);\n", encoding="utf-8")
        errors = validate(self.lock_path, self.source)
        self.assertTrue(any("SHA-256 mismatch for include/tinyasr.h" in error for error in errors), errors)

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
