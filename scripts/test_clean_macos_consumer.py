#!/usr/bin/env python3
"""Run a fresh macOS Flutter consumer with Cargo removed from PATH."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import pathlib
import platform
import shutil
import subprocess
import tempfile

from package_tinyasr_corresponding_source import verify_source_bundle


ROOT = pathlib.Path(__file__).resolve().parents[1]
ARTIFACT = ROOT / "native/artifacts/macos-arm64/libtinyasr.dylib"
CHECKSUM = ROOT / "native/artifacts/macos-arm64/libtinyasr.dylib.sha256"
SOURCE_BUNDLE = ROOT / "native/artifacts/macos-arm64/tinyasr-corresponding-source.zip"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--flutter", default="flutter")
    args = parser.parse_args()
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        parser.error("The candidate consumer proof currently targets macOS arm64.")
    flutter = shutil.which(args.flutter)
    if flutter is None:
        parser.error(f"Flutter executable not found: {args.flutter}")
    if not ARTIFACT.is_file() or not CHECKSUM.is_file():
        parser.error("Build the macOS arm64 candidate before testing the consumer.")
    expected = CHECKSUM.read_text(encoding="utf-8").strip()
    actual = hashlib.sha256(ARTIFACT.read_bytes()).hexdigest()
    if actual != expected:
        parser.error("The candidate library does not match its SHA-256 file.")
    if not SOURCE_BUNDLE.is_file():
        parser.error("The macOS candidate has no matching corresponding-source ZIP.")
    lock = json.loads((ROOT / "native/upstream/tinyasr.lock.json").read_text(encoding="utf-8"))
    try:
        verify_source_bundle(
            SOURCE_BUNDLE,
            expected_artifact_sha256=actual,
            expected_target="macos-arm64",
            expected_lock=lock,
        )
    except (OSError, ValueError) as error:
        parser.error(f"The candidate corresponding-source ZIP is invalid: {error}")

    env = os.environ.copy()
    env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    if shutil.which("cargo", path=env["PATH"]) is not None:
        parser.error("Cargo unexpectedly remains available in the consumer PATH.")
    print("Consumer Cargo lookup: unavailable (not in PATH)", flush=True)

    with tempfile.TemporaryDirectory(prefix="flutter_tinyasr_consumer_") as temp:
        consumer = pathlib.Path(temp) / "consumer"
        subprocess.run(
            [
                flutter,
                "create",
                "--template=app",
                "--platforms=macos",
                "--no-pub",
                str(consumer),
            ],
            check=True,
            env=env,
        )
        pubspec = consumer / "pubspec.yaml"
        text = pubspec.read_text(encoding="utf-8")
        marker = "dependencies:\n  flutter:\n    sdk: flutter\n"
        replacement = (
            marker
            + "  flutter_tinyasr:\n"
            + f"    path: {json.dumps(str(ROOT))}\n"
        )
        if marker not in text:
            raise RuntimeError("Could not add the SDK path dependency to the consumer.")
        pubspec.write_text(text.replace(marker, replacement, 1), encoding="utf-8")

        test = consumer / "test/native_consumer_test.dart"
        test.write_text(
            """import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';
import 'package:flutter_tinyasr/src/runtime/native/tinyasr_bindings_generated.dart' as tinyasr;

void main() {
  test('loads the packaged native API without Cargo', () async {
    final asr = FlutterASR();
    try {
      final info = await asr.runtime.info();
      expect(info.reason, contains('runtime.info() does not start a worker'));
      expect(tinyasr.tinyasr_version(), 10);
    } finally {
      await asr.dispose();
    }
  });
}
""",
            encoding="utf-8",
        )
        subprocess.run([flutter, "pub", "get"], check=True, env=env, cwd=consumer)
        subprocess.run(
            [flutter, "test", "test/native_consumer_test.dart", "--reporter", "expanded"],
            check=True,
            env=env,
            cwd=consumer,
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
