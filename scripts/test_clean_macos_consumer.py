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
    smoke_dir_value = os.environ.get("TINYASR_SMOKE_DIR")
    if not smoke_dir_value:
        parser.error("Set TINYASR_SMOKE_DIR to a provisioned native smoke fixture directory.")
    smoke_dir = pathlib.Path(smoke_dir_value).resolve()
    for fixture in ("recognizer.tzf", "silero_vad.onnx"):
        if not (smoke_dir / fixture).is_file():
            parser.error(f"Missing consumer smoke fixture: {smoke_dir / fixture}")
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
        asset_dir = consumer / "assets" / "smoke"
        asset_dir.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(smoke_dir / "recognizer.tzf", asset_dir / "recognizer.tzf")
        shutil.copyfile(smoke_dir / "silero_vad.onnx", asset_dir / "silero_vad.onnx")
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
        text = text.replace(marker, replacement, 1)
        dev_marker = "dev_dependencies:\n"
        dev_replacement = (
            dev_marker
            + "  cross_file: ^0.4.1\n"
            + "  cross_file_io: ^1.0.0\n"
            + "  integration_test:\n"
            + "    sdk: flutter\n"
        )
        if dev_marker not in text:
            raise RuntimeError("Could not add integration-test dependencies to the consumer.")
        text = text.replace(dev_marker, dev_replacement, 1)
        flutter_marker = "  uses-material-design: true\n"
        flutter_replacement = (
            flutter_marker
            + "\n  assets:\n"
            + "    - assets/smoke/recognizer.tzf\n"
            + "    - assets/smoke/silero_vad.onnx\n"
        )
        if flutter_marker not in text:
            raise RuntimeError("Could not add the smoke fixtures to the consumer assets.")
        pubspec.write_text(text.replace(flutter_marker, flutter_replacement, 1), encoding="utf-8")

        test = consumer / "integration_test/native_consumer_test.dart"
        test.parent.mkdir(parents=True, exist_ok=True)
        test_source = """import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:cross_file_io/cross_file_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('loads the packaged native API without Cargo', (tester) async {
    CrossFileIO.registerWith();
    final asr = FlutterASR();
    final selectedDirectory = await Directory.systemTemp.createTemp('tinyasr consumer ');
    try {
      final recognizerData = await rootBundle.load('assets/smoke/recognizer.tzf');
      final vadData = await rootBundle.load('assets/smoke/silero_vad.onnx');
      final recognizerFile = File('${selectedDirectory.path}/recognizer.tzf');
      final vadFile = File('${selectedDirectory.path}/silero_vad.onnx');
      await recognizerFile.writeAsBytes(
        recognizerData.buffer.asUint8List(
          recognizerData.offsetInBytes,
          recognizerData.lengthInBytes,
        ),
      );
      await vadFile.writeAsBytes(
        vadData.buffer.asUint8List(vadData.offsetInBytes, vadData.lengthInBytes),
      );
      final model = await asr.model.load(
        XFile.fileSystem(path: recognizerFile.path),
        vad: XFile.fileSystem(path: vadFile.path),
        id: 'clean-macos-consumer',
      );
      await asr.model.warmup(model);
      final info = await asr.runtime.info();
      expect(info.runtimeAvailable, isTrue);
      expect(info.apiVersion, 10);
      await asr.model.unload(model);
      await asr.model.remove(model.id);
    } finally {
      await asr.dispose();
      await selectedDirectory.delete(recursive: true);
    }
  });
}
"""
        test.write_text(
            test_source,
            encoding="utf-8",
        )
        subprocess.run([flutter, "pub", "get"], check=True, env=env, cwd=consumer)
        subprocess.run(
            [flutter, "test", "integration_test/native_consumer_test.dart", "-d", "macos"],
            check=True,
            env=env,
            cwd=consumer,
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
