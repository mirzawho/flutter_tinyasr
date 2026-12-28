import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';

const _artifactPath = 'native/artifacts/macos-arm64/libtinyasr.dylib';
const _checksumPath = 'native/artifacts/macos-arm64/libtinyasr.dylib.sha256';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;

    final target = input.config.code;
    if (target.targetOS != OS.macOS ||
        target.targetArchitecture != Architecture.arm64) {
      return;
    }

    final artifact = input.packageRoot.resolve(_artifactPath);
    final checksum = input.packageRoot.resolve(_checksumPath);
    final artifactFile = File.fromUri(artifact);
    final checksumFile = File.fromUri(checksum);
    if (!await artifactFile.exists()) return;
    if (!await checksumFile.exists()) {
      throw StateError('The TinyASR candidate library has no SHA-256 file.');
    }

    final expected = (await checksumFile.readAsString()).trim();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expected)) {
      throw StateError('The TinyASR candidate SHA-256 is malformed.');
    }
    final actual = sha256.convert(await artifactFile.readAsBytes()).toString();
    if (actual != expected) {
      throw StateError(
        'The TinyASR candidate library failed its SHA-256 check.',
      );
    }

    output.dependencies.add(artifact);
    output.dependencies.add(checksum);
    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: 'tinyasr',
        linkMode: DynamicLoadingBundled(),
        file: artifact,
      ),
    );
  });
}
