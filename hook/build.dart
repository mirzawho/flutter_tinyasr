import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';

const _artifactPath = 'native/artifacts/macos-arm64/libtinyasr.dylib';
const _checksumPath = 'native/artifacts/macos-arm64/libtinyasr.dylib.sha256';

({String artifact, String checksum, String? androidAbi})? _candidateFor(
  OS os,
  Architecture architecture,
) {
  if (os == OS.macOS && architecture == Architecture.arm64) {
    return (artifact: _artifactPath, checksum: _checksumPath, androidAbi: null);
  }
  if (os != OS.android) return null;

  return switch (architecture) {
    Architecture.arm64 => (
      artifact: 'native/artifacts/android-arm64-v8a/libtinyasr.so',
      checksum: 'native/artifacts/android-arm64-v8a/libtinyasr.so.sha256',
      androidAbi: 'arm64-v8a',
    ),
    Architecture.x64 => (
      artifact: 'native/artifacts/android-x86_64/libtinyasr.so',
      checksum: 'native/artifacts/android-x86_64/libtinyasr.so.sha256',
      androidAbi: 'x86_64',
    ),
    _ => throw UnsupportedError(
      'TinyASR Android artifacts support arm64-v8a and x86_64; '
      'requested ABI architecture is ${architecture.name}.',
    ),
  };
}

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;

    final target = input.config.code;
    final candidate = _candidateFor(target.targetOS, target.targetArchitecture);
    if (candidate == null) return;

    final artifact = input.packageRoot.resolve(candidate.artifact);
    final checksum = input.packageRoot.resolve(candidate.checksum);
    final artifactFile = File.fromUri(artifact);
    final checksumFile = File.fromUri(checksum);
    if (!await artifactFile.exists()) {
      if (candidate.androidAbi != null) {
        throw StateError(
          'TinyASR Android candidate for ${candidate.androidAbi} is missing '
          'at ${candidate.artifact}. Build it with '
          'scripts/build_android_candidate.sh <fresh-pinned-tinyasr-checkout>.',
        );
      }
      return;
    }
    if (!await checksumFile.exists()) {
      throw StateError(
        'The TinyASR candidate for '
        '${candidate.androidAbi ?? 'macOS arm64'} has no SHA-256 file.',
      );
    }

    final expected = (await checksumFile.readAsString()).trim();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expected)) {
      throw StateError(
        'The TinyASR candidate checksum for '
        '${candidate.androidAbi ?? 'macOS arm64'} is malformed.',
      );
    }
    final actual = sha256.convert(await artifactFile.readAsBytes()).toString();
    if (actual != expected) {
      throw StateError(
        'The TinyASR candidate for '
        '${candidate.androidAbi ?? 'macOS arm64'} failed its SHA-256 check.',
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
