#!/usr/bin/env python3
"""Negative checks for TinyASR corresponding-source package validation."""

from __future__ import annotations

import io
import json
import pathlib
import sys
import tarfile
import tempfile
import unittest
import zipfile

import package_tinyasr_corresponding_source as source_package


ROOT = pathlib.Path(__file__).resolve().parents[1]
BUNDLE_PATH = ROOT / "web/runtime/tinyasr-corresponding-source.zip"
LOCK = json.loads((ROOT / "native/upstream/tinyasr.lock.json").read_text(encoding="utf-8"))


class CorrespondingSourcePackageTests(unittest.TestCase):
    def setUp(self) -> None:
        with zipfile.ZipFile(BUNDLE_PATH) as bundle:
            self.entries = {name: bundle.read(name) for name in bundle.namelist()}
        self.manifest = json.loads(self.entries["source-manifest.json"])

    def write_bundle(self, entries: dict[str, bytes]) -> pathlib.Path:
        handle = tempfile.NamedTemporaryFile(suffix=".zip", delete=False)
        handle.close()
        path = pathlib.Path(handle.name)
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as bundle:
            for name, content in sorted(entries.items()):
                bundle.writestr(name, content)
        self.addCleanup(path.unlink, missing_ok=True)
        return path

    def rejected(self, entries: dict[str, bytes], message: str) -> None:
        with self.assertRaisesRegex(ValueError, message):
            source_package.verify_source_bundle(
                self.write_bundle(entries),
                expected_artifact_sha256=self.manifest["artifact"]["sha256"],
                expected_target="web",
                expected_lock=LOCK,
            )

    def with_manifest(self, entries: dict[str, bytes], manifest: dict[str, object]) -> dict[str, bytes]:
        updated = dict(entries)
        updated["source-manifest.json"] = (json.dumps(manifest, sort_keys=True) + "\n").encode()
        return updated

    def test_rejects_artifact_identity_mismatch(self) -> None:
        manifest = json.loads(json.dumps(self.manifest))
        manifest["artifact"]["sha256"] = "0" * 64
        self.rejected(self.with_manifest(self.entries, manifest), "artifact SHA-256")

    def test_rejects_missing_patch(self) -> None:
        patch_path = LOCK["localPatches"][0]["path"]
        entries = dict(self.entries)
        entries.pop(f"wrapper/{patch_path}")
        self.rejected(entries, "missing wrapper source")

    def test_rejects_missing_required_upstream_source(self) -> None:
        manifest = self.manifest["upstream"]
        archive_path = manifest["sourceArchivePath"]
        tar_bytes = self.entries[archive_path]
        rebuilt = io.BytesIO()
        with tarfile.open(fileobj=io.BytesIO(tar_bytes), mode="r:") as archive:
            with tarfile.open(fileobj=rebuilt, mode="w:") as output:
                for member in archive.getmembers():
                    if member.name == "tinyasr/src/lib.rs":
                        continue
                    source = archive.extractfile(member) if member.isfile() else None
                    output.addfile(member, source)
        entries = dict(self.entries)
        entries[archive_path] = rebuilt.getvalue()
        changed = json.loads(json.dumps(self.manifest))
        changed["upstream"]["sourceArchiveSha256"] = source_package.sha256(entries[archive_path])
        entries = self.with_manifest(entries, changed)
        self.rejected(entries, "missing or mismatches src/lib\.rs")

    def test_rejects_missing_notice(self) -> None:
        entries = dict(self.entries)
        entries.pop("wrapper/THIRD_PARTY_NOTICES.md")
        self.rejected(entries, "missing wrapper source")

    def test_rejects_unreviewed_source_path_inventory(self) -> None:
        manifest = json.loads(json.dumps(self.manifest))
        manifest["upstream"]["sourceArchivePaths"].append("models")
        self.rejected(self.with_manifest(self.entries, manifest), "path inventory")

    def test_rejects_unreviewed_bundle_member(self) -> None:
        entries = dict(self.entries)
        entries["wrapper/unreviewed.txt"] = b"unreviewed source"
        self.rejected(entries, "unreviewed paths")

    def test_rejects_model_payload_in_runtime_source_archive(self) -> None:
        archive_path = self.manifest["upstream"]["sourceArchivePath"]
        rebuilt = io.BytesIO()
        with tarfile.open(fileobj=io.BytesIO(self.entries[archive_path]), mode="r:") as archive:
            with tarfile.open(fileobj=rebuilt, mode="w:") as output:
                for member in archive.getmembers():
                    source = archive.extractfile(member) if member.isfile() else None
                    output.addfile(member, source)
                extra = tarfile.TarInfo("tinyasr/models/unrelated-weight.tzf")
                extra.size = 6
                output.addfile(extra, io.BytesIO(b"weight"))
        entries = dict(self.entries)
        entries[archive_path] = rebuilt.getvalue()
        manifest = json.loads(json.dumps(self.manifest))
        manifest["upstream"]["sourceArchiveSha256"] = source_package.sha256(entries[archive_path])
        self.rejected(self.with_manifest(entries, manifest), "unlisted path")


if __name__ == "__main__":
    unittest.main()
