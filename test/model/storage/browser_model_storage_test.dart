import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/model/asr_model.dart';
import 'package:flutter_tinyasr/src/model/storage/browser_model_storage.dart';

void main() {
  group('Browser model storage contracts', () {
    test('copies caller bytes and records stable artifact integrity data', () {
      final callerBytes = Uint8List.fromList([1, 2, 3, 4]);
      final artifact = BrowserModelArtifactInput(
        name: 'recognizer',
        sha256: sha256.convert(callerBytes).toString(),
        bytes: callerBytes,
      );
      callerBytes[0] = 9;
      final exposedCopy = artifact.bytes;
      exposedCopy[1] = 8;

      expect(artifact.bytes, [1, 2, 3, 4]);
      expect(
        BrowserModelInstallation(
          id: 'custom-en-v1',
          sourceKind: ModelSourceKind.customUrl,
          kind: ModelKind.recognizer,
          languages: const ['en'],
          revision: 'sha256:example-revision',
          artifacts: [artifact],
        ).artifacts,
        hasLength(1),
      );
    });

    test('rejects external file registrations as managed installs', () {
      expect(
        () => BrowserModelInstallation(
          id: 'picked-file',
          sourceKind: ModelSourceKind.selectedFile,
          kind: ModelKind.recognizer,
          languages: const [],
          revision: 'external-file',
          artifacts: [
            BrowserModelArtifactInput(
              name: 'recognizer',
              sha256: List.filled(64, '0').join(),
              bytes: Uint8List.fromList([1]),
            ),
          ],
        ),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.invalidModelSource,
          ),
        ),
      );
    });

    test('round trips a complete manifest without changing identity', () {
      final manifest = BrowserModelManifest(
        schemaVersion: BrowserModelManifest.currentSchemaVersion,
        id: 'catalog-en',
        sourceKind: ModelSourceKind.catalog,
        storageAdapter: BrowserStorageAdapter.opfs,
        kind: ModelKind.recognizer,
        languages: const ['en', 'fa'],
        revision: 'tinyasr-lock-revision',
        runtimeCompatibility: 'tinyasr-api-10',
        artifacts: const [
          BrowserModelArtifactReference(
            name: 'recognizer',
            sha256: '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
            sizeBytes: 123,
          ),
          BrowserModelArtifactReference(
            name: 'vad',
            sha256: 'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789',
            sizeBytes: 45,
          ),
        ],
        committedAt: DateTime.utc(2026, 12, 28, 12),
      );

      final decoded = BrowserModelManifest.fromJson(manifest.toJson());

      expect(decoded.id, manifest.id);
      expect(decoded.sourceKind, manifest.sourceKind);
      expect(decoded.storageAdapter, manifest.storageAdapter);
      expect(decoded.kind, manifest.kind);
      expect(decoded.languages, manifest.languages);
      expect(decoded.revision, manifest.revision);
      expect(decoded.runtimeCompatibility, manifest.runtimeCompatibility);
      expect(
        decoded.artifacts
            .map(
              (artifact) => [
                artifact.name,
                artifact.sha256,
                artifact.sizeBytes,
              ],
            )
            .toList(),
        manifest.artifacts
            .map(
              (artifact) => [
                artifact.name,
                artifact.sha256,
                artifact.sizeBytes,
              ],
            )
            .toList(),
      );
      expect(decoded.committedAt, manifest.committedAt);
    });

    test('reads earlier manifests without optional catalog metadata', () {
      final oldManifest = <String, Object?>{
        'schemaVersion': BrowserModelManifest.currentSchemaVersion,
        'id': 'catalog-en',
        'sourceKind': 'catalog',
        'storageAdapter': 'indexedDb',
        'revision': 'tinyasr-lock-revision',
        'runtimeCompatibility': 'tinyasr-api-10',
        'artifacts': const [
          {
            'name': 'recognizer',
            'sha256': '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
            'sizeBytes': 123,
          },
        ],
        'committedAt': '2026-12-28T12:00:00Z',
      };

      final decoded = BrowserModelManifest.fromJson(oldManifest);

      expect(decoded.kind, ModelKind.recognizer);
      expect(decoded.languages, isEmpty);
    });

    test(
      'rejects unknown manifest schema and browser storage is typed off Web',
      () async {
        expect(
          () => BrowserModelManifest.fromJson({
            'schemaVersion': 999,
            'id': 'example',
            'sourceKind': 'catalog',
            'revision': 'one',
            'artifacts': const [],
            'committedAt': '2026-12-28T12:00:00Z',
          }),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelCorrupted,
            ),
          ),
        );
        await expectLater(
          BrowserModelStorage.open(),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.unsupportedPlatform,
            ),
          ),
        );
      },
    );
  });
}
