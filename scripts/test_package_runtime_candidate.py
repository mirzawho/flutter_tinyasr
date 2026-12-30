#!/usr/bin/env python3
"""Regression tests for immutable runtime candidate packaging and verification."""

from __future__ import annotations

import json
import pathlib
import tempfile
import unittest
import zipfile

import package_runtime_candidate as runtime_package


ROOT = pathlib.Path(__file__).resolve().parents[1]
WASM = ROOT / "web/runtime/tinyasr.wasm"
SOURCE_BUNDLE = ROOT / "web/runtime/tinyasr-corresponding-source.zip"


class RuntimeCandidateTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temporary.name)
        self.candidate = self.root / "candidate.zip"
        runtime_package.package_candidate(
            type(
                "PackageArgs",
                (),
                {
                    "artifact": WASM,
                    "source_bundle": SOURCE_BUNDLE,
                    "artifact_id": "test-run-42-attempt-1-web-wasm32",
                    "platform": "web",
                    "triple": "wasm32-unknown-unknown",
                    "toolchain_name": "Rust",
                    "toolchain_version": "1.98.1",
                    "toolchain_sdk": None,
                    "recipe": "scripts/build_web_candidate.sh",
                    "profile": "release",
                    "feature": ["std", "c-api"],
                    "flag": ["-C target-feature=+simd128"],
                    "configuration": None,
                    "output": self.candidate,
                },
            )()
        )

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def read_members(self, path: pathlib.Path | None = None) -> dict[str, bytes]:
        with zipfile.ZipFile(path or self.candidate) as archive:
            return {name: archive.read(name) for name in archive.namelist()}

    def write_members(self, members: dict[str, bytes], name: str) -> pathlib.Path:
        path = self.root / name
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for member, content in sorted(members.items()):
                archive.writestr(member, content)
        return path

    def rejected(self, path: pathlib.Path, message: str, **kwargs: str) -> None:
        with self.assertRaisesRegex(ValueError, message):
            runtime_package.verify_candidate_archive(path, **kwargs)

    def test_candidate_archive_binds_artifact_sources_notices_and_target(self) -> None:
        manifest = runtime_package.verify_candidate_archive(
            self.candidate,
            expected_platform="web",
            expected_triple="wasm32-unknown-unknown",
        )
        self.assertEqual(manifest["artifactId"], "test-run-42-attempt-1-web-wasm32")
        self.assertEqual(manifest["upstream"]["apiVersion"], 10)
        self.assertEqual(len(manifest["correspondingSource"]), 2)
        self.assertEqual(len(manifest["noticeReferences"]), len(runtime_package.NOTICE_PATHS))

    def test_rejects_wrong_consumer_target(self) -> None:
        self.rejected(
            self.candidate,
            "requested consumer target",
            expected_platform="linux",
            expected_triple="x86_64-unknown-linux-gnu",
        )

    def test_rejects_manifest_target_that_disagrees_with_corresponding_source(self) -> None:
        members = self.read_members()
        manifest = json.loads(members["artifact-manifest.json"])
        manifest["target"]["platform"] = "linux"
        manifest["artifactKind"] = "native-library"
        members["artifact-manifest.json"] = (
            json.dumps(manifest, indent=2, sort_keys=True) + "\n"
        ).encode("utf-8")
        self.rejected(
            self.write_members(members, "mismatched-platform.zip"),
            "platform and triple do not match its corresponding-source target",
        )

    def test_rejects_manifest_triple_that_disagrees_with_corresponding_source(self) -> None:
        members = self.read_members()
        manifest = json.loads(members["artifact-manifest.json"])
        manifest["target"]["triple"] = "x86_64-unknown-linux-gnu"
        members["artifact-manifest.json"] = (
            json.dumps(manifest, indent=2, sort_keys=True) + "\n"
        ).encode("utf-8")
        self.rejected(
            self.write_members(members, "mismatched-triple.zip"),
            "platform and triple do not match its corresponding-source target",
        )

    def test_rejects_runtime_bytes_that_do_not_match_manifest(self) -> None:
        members = self.read_members()
        members["runtime/tinyasr.wasm"] = b"not the recorded runtime"
        self.rejected(
            self.write_members(members, "bad-artifact.zip"),
            "runtime artifact does not match",
        )

    def test_rejects_corresponding_source_archive_mismatch(self) -> None:
        members = self.read_members()
        members[runtime_package.SOURCE_BUNDLE_PATH] = b"changed source archive"
        self.rejected(
            self.write_members(members, "bad-source.zip"),
            "corresponding-source archive checksum mismatch",
        )

    def test_rejects_duplicate_corresponding_source_identity(self) -> None:
        members = self.read_members()
        manifest = json.loads(members["artifact-manifest.json"])
        manifest["correspondingSource"].append(
            json.loads(json.dumps(manifest["correspondingSource"][0]))
        )
        members["artifact-manifest.json"] = (
            json.dumps(manifest, indent=2, sort_keys=True) + "\n"
        ).encode("utf-8")
        self.rejected(
            self.write_members(members, "duplicate-source.zip"),
            "one pinned upstream and one wrapper source record",
        )

    def test_rejects_notice_payload_that_differs_from_source(self) -> None:
        members = self.read_members()
        members["notices/THIRD_PARTY_NOTICES.md"] += b"\nextra"
        self.rejected(
            self.write_members(members, "bad-notice.zip"),
            "notice differs from the corresponding source",
        )

    def test_rejects_missing_required_candidate_notice(self) -> None:
        members = self.read_members()
        members.pop("notices/THIRD_PARTY_NOTICES.md")
        manifest = json.loads(members["artifact-manifest.json"])
        manifest["noticeReferences"].remove("notices/THIRD_PARTY_NOTICES.md")
        members["artifact-manifest.json"] = (
            json.dumps(manifest, indent=2, sort_keys=True) + "\n"
        ).encode("utf-8")
        members["SHA256SUMS.txt"] = "".join(
            f"{runtime_package.sha256(content)}  {path}\n"
            for path, content in sorted(members.items())
            if path != "SHA256SUMS.txt"
        ).encode("utf-8")
        self.rejected(
            self.write_members(members, "missing-notice.zip"),
            "notice inventory is incomplete",
        )

    def test_rejects_candidate_zip_sidecar_mismatch(self) -> None:
        sidecar = self.candidate.with_suffix(".zip.sha256")
        self.assertEqual(
            sidecar.read_text(encoding="ascii").strip(),
            runtime_package.sha256(self.candidate.read_bytes()),
        )
        sidecar.write_text("0" * 64 + "\n", encoding="ascii")
        with self.assertRaisesRegex(ValueError, "does not match its SHA-256 sidecar"):
            runtime_package.verify_candidate_sidecar(self.candidate)

    def test_rejects_unreviewed_candidate_member(self) -> None:
        members = self.read_members()
        members["runtime/unreviewed.txt"] = b"unexpected"
        self.rejected(
            self.write_members(members, "unreviewed.zip"),
            "unreviewed payload paths",
        )


if __name__ == "__main__":
    unittest.main()
