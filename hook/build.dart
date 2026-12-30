import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';

const _artifactPath = 'native/artifacts/macos-arm64/libtinyasr.dylib';
const _checksumPath = 'native/artifacts/macos-arm64/libtinyasr.dylib.sha256';
const _linuxArtifactPath = 'native/artifacts/linux-x86_64/libtinyasr.so';
const _linuxChecksumPath = 'native/artifacts/linux-x86_64/libtinyasr.so.sha256';
const _linuxTargetPath =
    'native/artifacts/linux-x86_64/libtinyasr.so.target.json';
const _linuxTarget = 'x86_64-unknown-linux-gnu';
const _windowsArtifactPath = 'native/artifacts/windows-x64/tinyasr.dll';
const _windowsChecksumPath = 'native/artifacts/windows-x64/tinyasr.dll.sha256';
const _windowsTargetPath =
    'native/artifacts/windows-x64/tinyasr.dll.target.json';
const _windowsTarget = 'x86_64-pc-windows-msvc';
const _windowsVisualStudioInstallVersion = '17.14.37930.15';
const _windowsMsvcToolset = '14.44.35207';
const _windowsSdkVersion = '10.0.26100.0';
const _tinyAsrCommit = '39021c5372df3d311c9968583c60331e03ab097b';
const _linuxDistribution = 'Ubuntu 22.04 x86_64';

({String abi, String artifact, String checksum}) _androidCandidate(
  Architecture architecture,
) => switch (architecture) {
  Architecture.arm64 => (
    abi: 'arm64-v8a',
    artifact: 'native/artifacts/android-arm64-v8a/libtinyasr.so',
    checksum: 'native/artifacts/android-arm64-v8a/libtinyasr.so.sha256',
  ),
  Architecture.x64 => (
    abi: 'x86_64',
    artifact: 'native/artifacts/android-x86_64/libtinyasr.so',
    checksum: 'native/artifacts/android-x86_64/libtinyasr.so.sha256',
  ),
  _ => throw UnsupportedError(
    'TinyASR Android artifacts support arm64-v8a and x86_64; '
    'requested ABI architecture is ${architecture.name}.',
  ),
};

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;

    final target = input.config.code;
    if (target.targetOS == OS.android) {
      final candidate = _androidCandidate(target.targetArchitecture);
      final artifact = input.packageRoot.resolve(candidate.artifact);
      final checksum = input.packageRoot.resolve(candidate.checksum);
      final artifactFile = File.fromUri(artifact);
      final checksumFile = File.fromUri(checksum);
      if (!await artifactFile.exists()) {
        throw StateError(
          'TinyASR Android ${candidate.abi} candidate is missing at '
          '${candidate.artifact}. Build it with '
          'scripts/build_android_candidate.sh <fresh-pinned-tinyasr-checkout>.',
        );
      }
      if (!await checksumFile.exists()) {
        throw StateError(
          'The TinyASR Android ${candidate.abi} candidate has no SHA-256 file.',
        );
      }
      final expected = (await checksumFile.readAsString()).trim();
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expected)) {
        throw StateError(
          'The TinyASR Android ${candidate.abi} SHA-256 is malformed.',
        );
      }
      final actual = sha256
          .convert(await artifactFile.readAsBytes())
          .toString();
      if (actual != expected) {
        throw StateError(
          'The TinyASR Android ${candidate.abi} candidate failed its SHA-256 check.',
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
      return;
    }

    if (target.targetOS == OS.windows &&
        target.targetArchitecture == Architecture.x64) {
      final artifact = input.packageRoot.resolve(_windowsArtifactPath);
      final checksum = input.packageRoot.resolve(_windowsChecksumPath);
      final targetMetadata = input.packageRoot.resolve(_windowsTargetPath);
      final artifactFile = File.fromUri(artifact);
      final checksumFile = File.fromUri(checksum);
      final targetFile = File.fromUri(targetMetadata);
      if (!await artifactFile.exists()) {
        throw StateError(
          'TinyASR Windows x86_64 candidate is missing at $_windowsArtifactPath. '
          'Build it with scripts/build_windows_candidate.ps1 '
          '<fresh-pinned-tinyasr-checkout>.',
        );
      }
      if (!await checksumFile.exists() || !await targetFile.exists()) {
        throw StateError(
          'The TinyASR Windows x86_64 candidate is missing its checksum or '
          'target identity sidecar.',
        );
      }

      final expected = (await checksumFile.readAsString()).trim();
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expected)) {
        throw StateError('The TinyASR Windows candidate SHA-256 is malformed.');
      }
      final bytes = await artifactFile.readAsBytes();
      final actual = sha256.convert(bytes).toString();
      if (actual != expected) {
        throw StateError(
          'The TinyASR Windows x86_64 candidate failed its SHA-256 check.',
        );
      }
      final hasPeHeader =
          bytes.length >= 64 && bytes[0] == 0x4d && bytes[1] == 0x5a;
      if (!hasPeHeader) {
        throw StateError('The TinyASR Windows candidate is not a PE image.');
      }
      final data = ByteData.sublistView(bytes);
      final peOffset = data.getUint32(0x3c, Endian.little);
      if (peOffset + 26 > bytes.length ||
          bytes[peOffset] != 0x50 ||
          bytes[peOffset + 1] != 0x45 ||
          bytes[peOffset + 2] != 0 ||
          bytes[peOffset + 3] != 0 ||
          data.getUint16(peOffset + 4, Endian.little) != 0x8664 ||
          data.getUint16(peOffset + 24, Endian.little) != 0x20b) {
        throw StateError(
          'The TinyASR Windows candidate is not a 64-bit x86_64 PE DLL.',
        );
      }
      final characteristics = data.getUint16(peOffset + 22, Endian.little);
      if ((characteristics & 0x2000) == 0) {
        throw StateError('The TinyASR Windows candidate is not a PE DLL.');
      }
      final metadata = jsonDecode(await targetFile.readAsString());
      if (metadata is! Map<String, dynamic> ||
          metadata['schemaVersion'] != 1 ||
          metadata['platform'] != 'windows' ||
          metadata['target'] != _windowsTarget ||
          metadata['architecture'] != 'x86_64' ||
          metadata['testedWindows'] is! String ||
          (metadata['testedWindows'] as String).isEmpty ||
          metadata['windowsBuild'] is! String ||
          metadata['rustVersion'] != '1.98.1' ||
          metadata['visualStudioVersion'] is! String ||
          (metadata['visualStudioVersion'] as String).isEmpty ||
          metadata['visualStudioInstallVersion'] !=
              _windowsVisualStudioInstallVersion ||
          metadata['msvcToolset'] != _windowsMsvcToolset ||
          metadata['windowsSdkVersion'] != _windowsSdkVersion ||
          metadata['tinyasrCommit'] != _tinyAsrCommit ||
          metadata['cApiVersion'] != 10 ||
          metadata['profile'] != 'release' ||
          metadata['features'] is! List ||
          !(metadata['features'] as List).contains('c-api') ||
          metadata['sha256'] != expected) {
        throw StateError(
          'The TinyASR Windows candidate target identity does not match '
          '$_windowsTarget, TinyASR API 10, and the locked source revision.',
        );
      }

      output.dependencies.add(artifact);
      output.dependencies.add(checksum);
      output.dependencies.add(targetMetadata);
      output.assets.code.add(
        CodeAsset(
          package: input.packageName,
          name: 'tinyasr',
          linkMode: DynamicLoadingBundled(),
          file: artifact,
        ),
      );
      return;
    }

    if (target.targetOS == OS.linux &&
        target.targetArchitecture == Architecture.x64) {
      final artifact = input.packageRoot.resolve(_linuxArtifactPath);
      final checksum = input.packageRoot.resolve(_linuxChecksumPath);
      final targetMetadata = input.packageRoot.resolve(_linuxTargetPath);
      final artifactFile = File.fromUri(artifact);
      final checksumFile = File.fromUri(checksum);
      final targetFile = File.fromUri(targetMetadata);
      if (!await artifactFile.exists()) {
        throw StateError(
          'TinyASR Linux x86_64 candidate is missing at $_linuxArtifactPath. '
          'Build it with scripts/build_linux_candidate.sh '
          '<fresh-pinned-tinyasr-checkout>.',
        );
      }
      if (!await checksumFile.exists() || !await targetFile.exists()) {
        throw StateError(
          'The TinyASR Linux x86_64 candidate is missing its checksum or '
          'target identity sidecar.',
        );
      }

      final expected = (await checksumFile.readAsString()).trim();
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expected)) {
        throw StateError('The TinyASR Linux candidate SHA-256 is malformed.');
      }
      final bytes = await artifactFile.readAsBytes();
      final actual = sha256.convert(bytes).toString();
      if (actual != expected) {
        throw StateError(
          'The TinyASR Linux x86_64 candidate failed its SHA-256 check.',
        );
      }
      if (bytes.length < 20 ||
          bytes[0] != 0x7f ||
          bytes[1] != 0x45 ||
          bytes[2] != 0x4c ||
          bytes[3] != 0x46 ||
          bytes[4] != 2 ||
          bytes[5] != 1 ||
          ByteData.sublistView(bytes).getUint16(18, Endian.little) != 62) {
        throw StateError(
          'The TinyASR Linux candidate is not a little-endian ELF64 '
          'x86_64 library.',
        );
      }
      final metadata = jsonDecode(await targetFile.readAsString());
      if (metadata is! Map<String, dynamic> ||
          metadata['schemaVersion'] != 1 ||
          metadata['target'] != _linuxTarget ||
          metadata['distribution'] != _linuxDistribution ||
          metadata['tinyasrCommit'] != _tinyAsrCommit ||
          metadata['cApiVersion'] != 10 ||
          metadata['minimumLibc'] != 'glibc 2.35' ||
          metadata['rustVersion'] != '1.98.1' ||
          metadata['gccVersion'] != '11.4.0' ||
          metadata['binutilsVersion'] != '2.38' ||
          metadata['profile'] != 'release' ||
          metadata['features'] is! List ||
          !(metadata['features'] as List).contains('c-api') ||
          metadata['sha256'] != expected) {
        throw StateError(
          'The TinyASR Linux candidate target identity does not match '
          '$_linuxTarget, TinyASR API 10, and the locked source revision.',
        );
      }

      output.dependencies.add(artifact);
      output.dependencies.add(checksum);
      output.dependencies.add(targetMetadata);
      output.assets.code.add(
        CodeAsset(
          package: input.packageName,
          name: 'tinyasr',
          linkMode: DynamicLoadingBundled(),
          file: artifact,
        ),
      );
      return;
    }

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
