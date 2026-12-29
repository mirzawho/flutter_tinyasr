import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';

const _artifactPath = 'native/artifacts/macos-arm64/libtinyasr.dylib';
const _checksumPath = 'native/artifacts/macos-arm64/libtinyasr.dylib.sha256';

({String artifact, String checksum, String target})? _candidateFor(
  OS os,
  Architecture architecture,
  IOSSdk? iosSdk,
) {
  if (os == OS.macOS) {
    return switch (architecture) {
      Architecture.arm64 => (
        artifact: _artifactPath,
        checksum: _checksumPath,
        target: 'macOS arm64',
      ),
      Architecture.x64 => (
        artifact: 'native/artifacts/macos-x86_64/libtinyasr.dylib',
        checksum: 'native/artifacts/macos-x86_64/libtinyasr.dylib.sha256',
        target: 'macOS x86_64',
      ),
      _ => throw UnsupportedError(
        'TinyASR macOS artifacts support arm64 and x86_64; '
        'requested architecture is ${architecture.name}.',
      ),
    };
  }

  if (os == OS.iOS) {
    return switch ((iosSdk, architecture)) {
      (IOSSdk.iPhoneOS, Architecture.arm64) => (
        artifact: 'native/artifacts/ios-arm64/libtinyasr.dylib',
        checksum: 'native/artifacts/ios-arm64/libtinyasr.dylib.sha256',
        target: 'iOS device arm64',
      ),
      (IOSSdk.iPhoneSimulator, Architecture.arm64) => (
        artifact: 'native/artifacts/ios-simulator-arm64/libtinyasr.dylib',
        checksum:
            'native/artifacts/ios-simulator-arm64/libtinyasr.dylib.sha256',
        target: 'iOS Simulator arm64',
      ),
      (IOSSdk.iPhoneSimulator, Architecture.x64) => (
        artifact: 'native/artifacts/ios-simulator-x86_64/libtinyasr.dylib',
        checksum:
            'native/artifacts/ios-simulator-x86_64/libtinyasr.dylib.sha256',
        target: 'iOS Simulator x86_64',
      ),
      _ => throw UnsupportedError(
        'TinyASR iOS artifacts support device arm64 and Simulator arm64/x86_64; '
        'requested SDK ${iosSdk?.type ?? 'unknown'} and architecture '
        '${architecture.name}.',
      ),
    };
  }

  return null;
}

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;

    final target = input.config.code;
    final candidate = _candidateFor(
      target.targetOS,
      target.targetArchitecture,
      target.targetOS == OS.iOS ? target.iOS.targetSdk : null,
    );
    if (candidate == null) return;
    if (target.targetOS == OS.iOS && target.iOS.targetVersion < 15) {
      throw StateError(
        'The TinyASR iOS candidates require an iOS deployment target of at '
        'least 15.0; the requested target is ${target.iOS.targetVersion}.',
      );
    }
    if (target.targetOS == OS.macOS && target.macOS.targetVersion < 12) {
      throw StateError(
        'The TinyASR macOS candidates require a macOS deployment target of '
        'at least 12.0; the requested target is ${target.macOS.targetVersion}.',
      );
    }

    final artifact = input.packageRoot.resolve(candidate.artifact);
    final checksum = input.packageRoot.resolve(candidate.checksum);
    final artifactFile = File.fromUri(artifact);
    final checksumFile = File.fromUri(checksum);
    if (!await artifactFile.exists()) {
      if (candidate.target == 'macOS arm64') return;
      throw StateError(
        'TinyASR ${candidate.target} candidate is missing at '
        '${candidate.artifact}. Build it with '
        'scripts/build_apple_candidate.sh <fresh-pinned-tinyasr-checkout>.',
      );
    }
    if (!await checksumFile.exists()) {
      throw StateError(
        'The TinyASR ${candidate.target} candidate has no SHA-256 file.',
      );
    }

    final expected = (await checksumFile.readAsString()).trim();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expected)) {
      throw StateError(
        'The TinyASR ${candidate.target} candidate checksum is malformed.',
      );
    }
    final actual = sha256.convert(await artifactFile.readAsBytes()).toString();
    if (actual != expected) {
      throw StateError(
        'The TinyASR ${candidate.target} candidate failed its SHA-256 check.',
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
