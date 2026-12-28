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


ROOT = pathlib.Path(__file__).resolve().parents[1]
ARTIFACT = ROOT / "native/artifacts/macos-arm64/libtinyasr.dylib"
CHECKSUM = ROOT / "native/artifacts/macos-arm64/libtinyasr.dylib.sha256"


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

void main() {
  test('loads the packaged native API without Cargo', () async {
    final asr = FlutterASR();
    try {
      final info = await asr.runtime.info();
      expect(info.runtimeAvailable, isTrue);
      expect(info.apiVersion, 10);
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
