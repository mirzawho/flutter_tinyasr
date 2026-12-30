#!/usr/bin/env python3
"""Provision pinned native smoke models and attributed public speech to temp."""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import pathlib
import subprocess
import sys
import tarfile
import urllib.request


ROOT = pathlib.Path(__file__).resolve().parents[1]
UPSTREAM_COMMIT = "39021c5372df3d311c9968583c60331e03ab097b"
ASSETS = {
    "recognizer.tzf": (
        "models/en-fa.tzf.gz",
        "026ec5da9f9eede7619f2c18e1fe2766a389dd6368f998572d2edc7cb9e36411",
        "35464d05b0f542c898a1194fb7d5abcb99f2743760abcf4dc48934e08a0583c8",
    ),
    "silero_vad.onnx": (
        "models/silero_vad.onnx.gz",
        "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13",
        "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31",
    ),
}
TINYLID_SOURCE_URL = (
    "https://huggingface.co/TelegramMessenger/TinyASR/resolve/"
    "fd84d0d9d53869464859e521b7e783ddae89f056/models/tinylid.bin.gz"
)
TINYLID_SOURCE_SHA256 = "40237963d6012b31ac8a62a3efe887f0a1a1a07ed6dd99bf0b3e48b739029876"
TINYLID_INSTALLED_SHA256 = "fd4535843d26625a3267b5ca269e145007c62188da718672930bb409653e64bc"
TINYPAR_SOURCE_URL = (
    "https://huggingface.co/TelegramMessenger/TinyASR/resolve/"
    "fd84d0d9d53869464859e521b7e783ddae89f056/models/tinypar.tpar.gz"
)
TINYPAR_SOURCE_SHA256 = "cc84c450dd4e4fd84932e09f1e4154cced22ce2026a2e949d26ceeca072a4d50"
TINYPAR_INSTALLED_SHA256 = "0a1d94dd4580a67ba3a38946ff66681e2640bf02e411604410a12b6103896ac9"
FIXTURE_NAME = "fleurs_en_test_3529855487992513201.wav"
FIXTURE_SHA256 = "b15246f0a22a7de701f6a6abd331edc7817ddd8795f3911af5e1c1d51cc77784"
FIXTURE_URL = (
    "https://huggingface.co/datasets/podscripter-project/test-fixtures/resolve/"
    "6e1c1eced6e68bb35b1f1d89c56478229201a2f7/en/" + FIXTURE_NAME
)
FLEURS_COMMIT = "70bb2e84b976b7e960aa89f1c648e09c59f894dd"
FIXTURE_SOURCE_COMMIT = "6e1c1eced6e68bb35b1f1d89c56478229201a2f7"
PERSIAN_FIXTURE_NAME = "fleurs_fa_test.wav"
PERSIAN_FIXTURE_MEMBER = "test/10039392309700583023.wav"
PERSIAN_FIXTURE_SHA256 = "392a5bb8819cdc1c056ccd2e5d7edf19acdb6092fc6e2cd0a48b0843c21a619d"
PERSIAN_FIXTURE_ARCHIVE_URL = (
    "https://huggingface.co/datasets/google/fleurs/resolve/"
    f"{FLEURS_COMMIT}/data/fa_ir/audio/test.tar.gz"
)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def write_verified(path: pathlib.Path, data: bytes, expected: str) -> None:
    if sha256(data) != expected:
        raise ValueError(f"Pinned SHA-256 mismatch for {path.name}.")
    if path.exists():
        if sha256(path.read_bytes()) != expected:
            raise FileExistsError(f"Refusing to replace different file: {path}")
        return
    path.write_bytes(data)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-dir", required=True, type=pathlib.Path)
    parser.add_argument(
        "--output-dir",
        type=pathlib.Path,
        default=pathlib.Path("/tmp/flutter_tinyasr_native_smoke"),
    )
    args = parser.parse_args()
    source = args.source_dir.resolve()
    output = args.output_dir.resolve()
    if output == ROOT or ROOT in output.parents:
        parser.error("Smoke models and speech must stay outside the repository.")

    subprocess.run(
        [
            sys.executable,
            str(ROOT / "scripts/check_upstream_lock.py"),
            "--source-dir",
            str(source),
        ],
        cwd=ROOT,
        check=True,
    )
    upstream_lock = json.loads(
        (ROOT / "native/upstream/tinyasr.lock.json").read_text()
    )
    output.mkdir(parents=True, exist_ok=True)
    for destination_name, (git_path, compressed_hash, raw_hash) in ASSETS.items():
        compressed = subprocess.check_output(
            ["git", "-C", str(source), "show", f"{UPSTREAM_COMMIT}:{git_path}"]
        )
        if sha256(compressed) != compressed_hash:
            raise ValueError(f"Pinned upstream model hash mismatch: {git_path}")
        write_verified(output / destination_name, gzip.decompress(compressed), raw_hash)

    tinylid_path = output / "tinylid.bin"
    if tinylid_path.exists():
        if sha256(tinylid_path.read_bytes()) != TINYLID_INSTALLED_SHA256:
            raise FileExistsError(f"Refusing to replace different file: {tinylid_path}")
    else:
        request = urllib.request.Request(
            TINYLID_SOURCE_URL,
            headers={"User-Agent": "flutter-tinyasr-native-smoke/1"},
        )
        with urllib.request.urlopen(request, timeout=60) as response:
            compressed = response.read()
        if sha256(compressed) != TINYLID_SOURCE_SHA256:
            raise ValueError("Pinned TinyLID source SHA-256 mismatch.")
        write_verified(
            tinylid_path,
            gzip.decompress(compressed),
            TINYLID_INSTALLED_SHA256,
        )

    tinypar_path = output / "tinypar.tpar"
    if tinypar_path.exists():
        if sha256(tinypar_path.read_bytes()) != TINYPAR_INSTALLED_SHA256:
            raise FileExistsError(f"Refusing to replace different file: {tinypar_path}")
    else:
        request = urllib.request.Request(
            TINYPAR_SOURCE_URL,
            headers={"User-Agent": "flutter-tinyasr-native-smoke/1"},
        )
        with urllib.request.urlopen(request, timeout=60) as response:
            compressed = response.read()
        if sha256(compressed) != TINYPAR_SOURCE_SHA256:
            raise ValueError("Pinned TinyPar source SHA-256 mismatch.")
        write_verified(
            tinypar_path,
            gzip.decompress(compressed),
            TINYPAR_INSTALLED_SHA256,
        )

    fixture_path = output / FIXTURE_NAME
    if fixture_path.exists():
        if sha256(fixture_path.read_bytes()) != FIXTURE_SHA256:
            raise FileExistsError(f"Refusing to replace different file: {fixture_path}")
    else:
        request = urllib.request.Request(
            FIXTURE_URL, headers={"User-Agent": "flutter-tinyasr-native-smoke/1"}
        )
        with urllib.request.urlopen(request, timeout=60) as response:
            write_verified(fixture_path, response.read(), FIXTURE_SHA256)

    persian_fixture_path = output / PERSIAN_FIXTURE_NAME
    if persian_fixture_path.exists():
        if sha256(persian_fixture_path.read_bytes()) != PERSIAN_FIXTURE_SHA256:
            raise FileExistsError(
                f"Refusing to replace different file: {persian_fixture_path}"
            )
    else:
        request = urllib.request.Request(
            PERSIAN_FIXTURE_ARCHIVE_URL,
            headers={"User-Agent": "flutter-tinyasr-native-smoke/1"},
        )
        with urllib.request.urlopen(request, timeout=60) as response:
            with tarfile.open(fileobj=response, mode="r|gz") as archive:
                for member in archive:
                    if member.name != PERSIAN_FIXTURE_MEMBER or not member.isfile():
                        continue
                    source_file = archive.extractfile(member)
                    if source_file is None:
                        raise ValueError(
                            "Pinned FLEURS Persian sample could not be extracted."
                        )
                    write_verified(
                        persian_fixture_path,
                        source_file.read(),
                        PERSIAN_FIXTURE_SHA256,
                    )
                    break
                else:
                    raise ValueError(
                        "Pinned FLEURS Persian sample was not found in its test archive."
                    )

    audio_fixture_dir = ROOT / "test/fixtures/audio"
    audio_manifest = json.loads((audio_fixture_dir / "manifest.json").read_text())
    for fixture in audio_manifest["fixtures"]:
        source_path = audio_fixture_dir / fixture["file"]
        write_verified(
            output / fixture["file"],
            source_path.read_bytes(),
            fixture["sha256"],
        )
    for fixture in audio_manifest.get("rejectionFixtures", []):
        source_path = audio_fixture_dir / fixture["file"]
        write_verified(
            output / fixture["file"],
            source_path.read_bytes(),
            fixture["sha256"],
        )

    benchmark_manifest = {
        "schemaVersion": 1,
        "runtime": {
            "repository": "dkaraush/tinyasr",
            "revision": UPSTREAM_COMMIT,
            "apiVersion": 10,
            "license": upstream_lock["runtime"]["license"],
            "sourceChecksums": {
                entry["path"]: entry["sha256"]
                for entry in upstream_lock["sourceFiles"]
            },
            "patches": upstream_lock["localPatches"],
        },
        "model": {
            "repository": "dkaraush/tinyasr",
            "revision": UPSTREAM_COMMIT,
            "artifacts": {
                name: {
                    "file": name,
                    "sourcePath": source_path,
                    "sourceSha256": source_hash,
                    "installedSha256": installed_hash,
                    "licenseEvidence": upstream_lock["models"][
                        "recognizer" if name == "recognizer.tzf" else "vad"
                    ]["licenseEvidence"],
                }
                for name, (source_path, source_hash, installed_hash) in ASSETS.items()
            },
        },
        "audio": {
            "file": FIXTURE_NAME,
            "sha256": FIXTURE_SHA256,
            "license": "CC-BY-4.0",
            "attribution": "Google FLEURS; Conneau et al. (2022)",
            "fixtureRepository": "podscripter-project/test-fixtures",
            "fixtureRevision": FIXTURE_SOURCE_COMMIT,
            "datasetRepository": "google/fleurs",
            "datasetRevision": FLEURS_COMMIT,
        },
    }
    manifest_path = output / "benchmark-fixture-manifest.json"
    manifest_contents = json.dumps(benchmark_manifest, indent=2, sort_keys=True) + "\n"
    if manifest_path.exists() and manifest_path.read_text() != manifest_contents:
        raise FileExistsError(
            f"Refusing to replace different benchmark fixture manifest: {manifest_path}"
        )
    if not manifest_path.exists():
        manifest_path.write_text(manifest_contents)

    print(
        "Provisioned pinned TinyASR API 10, TinyLID and TinyPar models with English/Persian FLEURS "
        f"fixtures in {output}"
    )
    print("Both speech fixtures are from Google FLEURS and licensed CC-BY 4.0.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
