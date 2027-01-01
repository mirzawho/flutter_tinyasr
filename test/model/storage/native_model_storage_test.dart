import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/model/asr_model.dart';
import 'package:flutter_tinyasr/src/model/storage/native_model_storage.dart';

void main() {
  group('Native managed model storage', () {
    test('owned artifact inputs transfer SDK buffers without copying', () {
      final bytes = Uint8List.fromList([1, 2, 3]);
      final input = NativeModelArtifactInput.fromOwnedBytes(
        name: 'recognizer',
        sha256: sha256.convert(bytes).toString(),
        bytes: bytes,
      );

      expect(identical(input.bytes, bytes), isTrue);
    });

    test('startup removes only expired temporary downloads', () async {
      final root = await Directory.systemTemp.createTemp('tinyasr-storage-');
      try {
        final downloads = Directory('${root.path}/downloads');
        await downloads.create();
        final expired = File('${downloads.path}/download-expired.part');
        final active = File('${downloads.path}/download-active.part');
        await expired.writeAsBytes([1]);
        await active.writeAsBytes([2]);
        await expired.setLastModified(
          DateTime.now().subtract(const Duration(days: 8)),
        );

        final storage = await NativeModelStorage.open(root: root);
        expect(await expired.exists(), isFalse);
        expect(await active.exists(), isTrue);
        await storage.close();
      } finally {
        await root.delete(recursive: true);
      }
    });

    test(
      'validates, stages and reads complete content-addressed installs',
      () async {
        final root = await Directory.systemTemp.createTemp('tinyasr-storage-');
        try {
          final storage = await NativeModelStorage.open(root: root);
          final sourceBytes = Uint8List.fromList([1, 2, 3, 4]);
          final installation = _installation(
            id: 'custom-en-v1',
            revision: 'revision-one',
            recognizer: sourceBytes,
            vad: Uint8List.fromList([8, 9]),
          );
          sourceBytes[0] = 9;

          final manifest = await storage.install(installation);
          final artifact = await storage.readArtifact(
            'custom-en-v1',
            'recognizer',
          );

          expect(manifest.revision, 'revision-one');
          expect(manifest.sourceKind, ModelSourceKind.customUrl);
          expect(manifest.kind, ModelKind.recognizer);
          expect(manifest.languages, ['en', 'fa']);
          final legacyManifest = Map<String, Object?>.from(manifest.toJson())
            ..remove('kind')
            ..remove('languages');
          final decodedLegacyManifest = NativeModelManifest.fromJson(
            legacyManifest,
          );
          expect(decodedLegacyManifest.kind, ModelKind.recognizer);
          expect(decodedLegacyManifest.languages, isEmpty);
          expect(artifact, [1, 2, 3, 4]);
          expect(await storage.isInstalled('custom-en-v1'), isTrue);
          expect((await storage.installed()).map((model) => model.id), [
            'custom-en-v1',
          ]);
          expect(
            await File(await storage.artifactPath('custom-en-v1', 'vad'))
                .exists(),
            isTrue,
          );
          await storage.close();
        } finally {
          await root.delete(recursive: true);
        }
      },
    );

    test(
      'rejects hash mismatch and preserves previous revision at every boundary',
      () async {
        final root = await Directory.systemTemp.createTemp('tinyasr-storage-');
        try {
          final storage = await NativeModelStorage.open(root: root);
          await storage.install(
            _installation(
              id: 'catalog-en',
              revision: 'stable-one',
              recognizer: Uint8List.fromList([10, 11]),
              vad: Uint8List.fromList([12, 13]),
            ),
          );

          await expectLater(
            storage.install(
              NativeManagedModelInstallation(
                id: 'bad-hash',
                sourceKind: ModelSourceKind.catalog,
                kind: ModelKind.recognizer,
                revision: 'bad',
                languages: const ['en'],
                artifacts: [
                  NativeModelArtifactInput(
                    name: 'recognizer',
                    sha256: List.filled(64, '0').join(),
                    bytes: Uint8List.fromList([1]),
                  ),
                ],
              ),
            ),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.modelCorrupted,
              ),
            ),
          );

          for (final (boundary, artifactIndex) in [
            (NativeModelStorageWriteBoundary.afterStagingRecord, -1),
            (NativeModelStorageWriteBoundary.afterArtifactWrite, 0),
            (NativeModelStorageWriteBoundary.afterArtifactWrite, 1),
            (NativeModelStorageWriteBoundary.beforeManifestCommit, -1),
          ]) {
            final faulted = await NativeModelStorage.open(
              root: root,
              faultInjector: (reachedBoundary, reachedIndex) async {
                if (reachedBoundary == boundary &&
                    reachedIndex == artifactIndex) {
                  throw const AsrException(
                    AsrExceptionCode.insufficientStorage,
                    'Injected disk-full failure.',
                  );
                }
              },
            );
            await expectLater(
              faulted.install(
                _installation(
                  id: 'catalog-en',
                  revision: 'must-not-publish',
                  recognizer: Uint8List.fromList([20, 21]),
                  vad: Uint8List.fromList([22, 23]),
                ),
              ),
              throwsA(
                isA<AsrException>().having(
                  (error) => error.code,
                  'code',
                  AsrExceptionCode.insufficientStorage,
                ),
              ),
            );
            expect(
              (await faulted.manifest('catalog-en'))?.revision,
              'stable-one',
            );
            expect(await faulted.readArtifact('catalog-en', 'recognizer'), [
              10,
              11,
            ]);
            await faulted.recover();
            await faulted.close();
          }
          await storage.close();
        } finally {
          await root.delete(recursive: true);
        }
      },
    );

    test(
      'recovery removes staged or missing data without losing shared payloads',
      () async {
        final root = await Directory.systemTemp.createTemp('tinyasr-storage-');
        try {
          final sharedVad = Uint8List.fromList([31, 32, 33]);
          final storage = await NativeModelStorage.open(root: root);
          await storage.install(
            _installation(
              id: 'model-a',
              revision: 'a',
              recognizer: Uint8List.fromList([41]),
              vad: sharedVad,
            ),
          );
          await storage.install(
            _installation(
              id: 'model-b',
              revision: 'b',
              recognizer: Uint8List.fromList([42]),
              vad: sharedVad,
            ),
          );
          await storage.remove('model-a');
          expect(await storage.readArtifact('model-b', 'vad'), sharedVad);

          final model = await storage.manifest('model-b');
          final missing = File(
            await storage.artifactPath('model-b', 'recognizer'),
          );
          await missing.delete();
          expect(await storage.isInstalled('model-b'), isFalse);
          expect(await storage.manifest('model-b'), isNull);
          expect(model?.revision, 'b');
          await storage.close();
        } finally {
          await root.delete(recursive: true);
        }
      },
    );

    test('cancellation before publish leaves no new installation', () async {
      final root = await Directory.systemTemp.createTemp('tinyasr-storage-');
      try {
        final cancellation = CancellationToken();
        final storage = await NativeModelStorage.open(
          root: root,
          faultInjector: (boundary, _) async {
            if (boundary ==
                NativeModelStorageWriteBoundary.afterStagingRecord) {
              cancellation.cancel();
            }
          },
        );
        await expectLater(
          storage.install(
            _installation(
              id: 'cancelled',
              revision: 'cancelled',
              recognizer: Uint8List.fromList([51]),
              vad: Uint8List.fromList([52]),
            ),
            cancellation: cancellation,
          ),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.cancelled,
            ),
          ),
        );
        expect(await storage.isInstalled('cancelled'), isFalse);
        await storage.close();
      } finally {
        await root.delete(recursive: true);
      }
    });

    test(
      'post-commit cleanup failure keeps the new revision installed',
      () async {
        final root = await Directory.systemTemp.createTemp('tinyasr-storage-');
        try {
          final oldRecognizer = Uint8List.fromList([71, 72]);
          final oldDigest = sha256.convert(oldRecognizer).toString();
          final initial = await NativeModelStorage.open(root: root);
          await initial.install(
            _installation(
              id: 'replace-me',
              revision: 'before',
              recognizer: oldRecognizer,
              vad: Uint8List.fromList([73]),
            ),
          );
          await initial.close();

          final replacing = await NativeModelStorage.open(
            root: root,
            faultInjector: (boundary, _) async {
              if (boundary ==
                  NativeModelStorageWriteBoundary.afterManifestCommit) {
                throw const AsrException(
                  AsrExceptionCode.nativeError,
                  'Injected cleanup failure after commit.',
                );
              }
            },
          );
          final installed = await replacing.install(
            _installation(
              id: 'replace-me',
              revision: 'after',
              recognizer: Uint8List.fromList([74, 75]),
              vad: Uint8List.fromList([76]),
            ),
          );
          expect(installed.revision, 'after');
          expect((await replacing.manifest('replace-me'))?.revision, 'after');
          await replacing.close();

          final recovered = await NativeModelStorage.open(root: root);
          expect((await recovered.manifest('replace-me'))?.revision, 'after');
          expect(
            await File('${root.path}/payloads/$oldDigest').exists(),
            isFalse,
          );
          await recovered.close();
        } finally {
          await root.delete(recursive: true);
        }
      },
    );

    test(
      'concurrent storage instances reject the busy writer safely',
      () async {
        final root = await Directory.systemTemp.createTemp('tinyasr-storage-');
        final writerEntered = Completer<void>();
        final releaseWriter = Completer<void>();
        try {
          final initial = await NativeModelStorage.open(root: root);
          await initial.install(
            _installation(
              id: 'target',
              revision: 'before',
              recognizer: Uint8List.fromList([81]),
              vad: Uint8List.fromList([82]),
            ),
          );
          await initial.install(
            _installation(
              id: 'unrelated',
              revision: 'keep',
              recognizer: Uint8List.fromList([83]),
              vad: Uint8List.fromList([84]),
            ),
          );
          await initial.close();

          final firstWriter = await NativeModelStorage.open(
            root: root,
            faultInjector: (boundary, _) async {
              if (boundary ==
                  NativeModelStorageWriteBoundary.afterStagingRecord) {
                writerEntered.complete();
                await releaseWriter.future;
              }
            },
          );
          final secondWriter = await NativeModelStorage.open(root: root);
          final pendingInstall = firstWriter.install(
            _installation(
              id: 'target',
              revision: 'after',
              recognizer: Uint8List.fromList([85]),
              vad: Uint8List.fromList([86]),
            ),
          );
          await writerEntered.future;
          await expectLater(
            secondWriter.install(
              _installation(
                id: 'target',
                revision: 'racing',
                recognizer: Uint8List.fromList([87]),
                vad: Uint8List.fromList([88]),
              ),
            ),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.resourceBusy,
              ),
            ),
          );
          releaseWriter.complete();
          await pendingInstall;
          expect((await secondWriter.manifest('target'))?.revision, 'after');
          expect((await secondWriter.manifest('unrelated'))?.revision, 'keep');
          await firstWriter.close();
          await secondWriter.close();
        } finally {
          if (!releaseWriter.isCompleted) releaseWriter.complete();
          await root.delete(recursive: true);
        }
      },
    );

    test('manifest identity corruption is removed without touching another install', () async {
      final root = await Directory.systemTemp.createTemp('tinyasr-storage-');
      try {
        final storage = await NativeModelStorage.open(root: root);
        final first = await storage.install(
          _installation(
            id: 'first',
            revision: 'first',
            recognizer: Uint8List.fromList([61]),
            vad: Uint8List.fromList([62]),
          ),
        );
        await storage.install(
          _installation(
            id: 'second',
            revision: 'second',
            recognizer: Uint8List.fromList([63]),
            vad: Uint8List.fromList([64]),
          ),
        );
        final firstFile = File(
          '${root.path}/manifests/${sha256.convert(utf8.encode('first'))}.json',
        );
        final mismatched = Map<String, Object?>.from(first.toJson())
          ..['id'] = 'second';
        await firstFile.writeAsString(jsonEncode(mismatched));

        expect(await storage.manifest('first'), isNull);
        expect((await storage.manifest('second'))?.revision, 'second');
        expect(await storage.readArtifact('second', 'recognizer'), [63]);
        await storage.close();
      } finally {
        await root.delete(recursive: true);
      }
    });
  });
}

NativeManagedModelInstallation _installation({
  required String id,
  required String revision,
  required Uint8List recognizer,
  required Uint8List vad,
}) => NativeManagedModelInstallation(
  id: id,
  sourceKind: ModelSourceKind.customUrl,
  kind: ModelKind.recognizer,
  revision: revision,
  languages: const ['en', 'fa'],
  runtimeCompatibility: 'tinyasr-api-10',
  artifacts: [_artifact('recognizer', recognizer), _artifact('vad', vad)],
);

NativeModelArtifactInput _artifact(String name, Uint8List bytes) =>
    NativeModelArtifactInput(
      name: name,
      sha256: sha256.convert(bytes).toString(),
      bytes: bytes,
    );
