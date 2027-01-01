import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cross_file/cross_file.dart';
import 'package:cross_file_io/cross_file_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/language/asr_language.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/model/asr_model.dart';
import 'package:flutter_tinyasr/src/model/download/model_artifact_downloader.dart';
import 'package:flutter_tinyasr/src/model/storage/native_model_storage.dart';
import 'package:flutter_tinyasr/src/runtime/native/native_model_store.dart';
import 'package:flutter_tinyasr/src/transcribe/transcription_session.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'model_catalog_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  CrossFileIO.registerWith();

  group('Native model lifecycle', () {
    test(
      'an uninstalled catalog TinyPar fails before runtime initialization',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'tinyasr-missing-tinypar-',
        );
        final runtime = _FakeNativeRuntime();
        final storage = await NativeModelStorage.open(
          root: Directory('${root.path}/managed'),
        );
        final store = NativeModelStore(
          ownerToken: Object(),
          runtime: runtime,
          storageFactory: () async => storage,
        );

        try {
          final paragraphModel = (await store.all()).singleWhere(
            (model) => model.kind == ModelKind.paragraphFormatting,
          );
          await expectLater(
            store.acquireForOperation(paragraphModel),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.modelNotInstalled,
              ),
            ),
          );
          expect(runtime.loadCalls, 0);
          expect((await store.get(paragraphModel.id)).isInstalled, isFalse);
        } finally {
          await store.dispose();
          await root.delete(recursive: true);
        }
      },
    );

    test('registers a selected source, warms idempotently and preserves caller files', () async {
      final root = await Directory.systemTemp.createTemp('tinyasr-lifecycle-');
      try {
        final recognizer = File('${root.path}/selected.tzf');
        final vad = File('${root.path}/selected-vad.onnx');
        await recognizer.writeAsBytes([1, 2, 3]);
        await vad.writeAsBytes([4, 5]);
        final runtime = _FakeNativeRuntime();
        final storage = await NativeModelStorage.open(
          root: Directory('${root.path}/managed'),
        );
        final owner = Object();
        final store = NativeModelStore(
          ownerToken: owner,
          runtime: runtime,
          storageFactory: () async => storage,
        );

        final model = await store.load(
          XFile.fileSystem(path: recognizer.path),
          vad: XFile.fileSystem(path: vad.path),
          id: 'selected-en',
        );
        expect(model.sourceKind, ModelSourceKind.selectedFile);
        expect(model.kind, ModelKind.recognizer);
        expect(model.languages, ['en', 'uz-Cyrl']);
        expect(model.isLoaded, isTrue);
        expect(model.isInstalled, isFalse);
        expect(await store.isInstalled(model.id), isFalse);
        expect(runtime.loadCalls, 1);

        await store.warmup(model);
        expect(runtime.loadCalls, 1);
        await recognizer.writeAsBytes([9, 9, 9]);
        await vad.writeAsBytes([8, 8]);
        final lease = await store.acquireForOperation(model);
        await expectLater(
          store.unload(model),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelInUse,
            ),
          ),
        );
        await expectLater(
          store.remove(model.id),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelInUse,
            ),
          ),
        );
        await lease.release();
        await lease.release();
        await store.unload(model);
        expect(runtime.unloadCalls, 1);
        expect((await store.get(model.id)).isLoaded, isFalse);
        await store.warmup(model);
        expect(runtime.loadCalls, 2);
        expect(runtime.recognizerBytesAtLoad, [
          [1, 2, 3],
          [1, 2, 3],
        ]);
        expect(runtime.vadBytesAtLoad, [
          [4, 5],
          [4, 5],
        ]);
        await store.unload(model);
        await store.remove(model.id);
        expect(await recognizer.readAsBytes(), [9, 9, 9]);
        expect(await vad.readAsBytes(), [8, 8]);
        await store.dispose();
        await expectLater(
          store.get(model.id),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.engineDisposed,
            ),
          ),
        );
      } finally {
        await root.delete(recursive: true);
      }
    });

    test('downloads verified custom artifacts without warming and keeps provenance', () async {
      final root = await Directory.systemTemp.createTemp(
        'tinyasr-custom-download-',
      );
      final tinypar = Uint8List.fromList([...'TPAR4'.codeUnits, 0, 0, 0, 1]);
      final responses = <String, Uint8List>{
        '/recognizer.tzf': fixtureEnglishRecognizer,
        '/vad.onnx': fixtureVad,
        '/tinylid.bin': fixtureTinyLid,
        '/tinypar.bin': tinypar,
      };
      var requests = 0;
      final storage = await NativeModelStorage.open(
        root: Directory('${root.path}/managed'),
      );
      final runtime = _FakeNativeRuntime();
      final downloader = ModelArtifactDownloader(
        client: MockClient((request) async {
          requests++;
          return http.Response.bytes(responses[request.url.path]!, 200);
        }),
        temporaryStorageFactory: () async => storage,
      );
      final store = NativeModelStore(
        ownerToken: Object(),
        runtime: runtime,
        storageFactory: () async => storage,
        downloader: downloader,
      );

      try {
        final recognizerUri = Uri.https(
          'models.example.test',
          '/recognizer.tzf',
          {'signature': 'private-token'},
        );
        final vadUri = Uri.https('models.example.test', '/vad.onnx');
        final tinylidUri = Uri.https('models.example.test', '/tinylid.bin');
        final tinyparUri = Uri.https('models.example.test', '/tinypar.bin');
        final model = await store.downloadFromUrl(
          recognizerUri,
          id: 'custom-en-fa-v1',
          sha256: sha256.convert(fixtureEnglishRecognizer).toString(),
          revision: 'model-revision-1',
          vadUri: vadUri,
          vadSha256: sha256.convert(fixtureVad).toString(),
          tinylidUri: tinylidUri,
          tinylidSha256: sha256.convert(fixtureTinyLid).toString(),
          tinyparUri: tinyparUri,
          tinyparSha256: sha256.convert(tinypar).toString(),
        );

        expect(model.sourceKind, ModelSourceKind.customUrl);
        expect(model.kind, ModelKind.recognizer);
        expect(model.revision, 'model-revision-1');
        expect(model.isInstalled, isTrue);
        expect(model.isLoaded, isFalse);
        expect(runtime.loadCalls, 0);
        expect(model.artifacts.map((item) => item.name), [
          'recognizer',
          'vad',
          'tinylid',
          'tinypar',
        ]);
        expect(
          model.artifacts.first.sourceUri,
          Uri.https('models.example.test', '/recognizer.tzf'),
        );
        expect(model.artifacts.first.sourceUri.query, isEmpty);
        expect(
          model.artifacts.first.installedSha256,
          sha256.convert(fixtureEnglishRecognizer).toString(),
        );
        expect(requests, 4);
        await expectLater(
          store.downloadFromUrl(
            recognizerUri,
            id: 'en-fa',
            sha256: sha256.convert(fixtureEnglishRecognizer).toString(),
            revision: 'model-revision-1',
            vadUri: vadUri,
            vadSha256: sha256.convert(fixtureVad).toString(),
          ),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelIncompatible,
            ),
          ),
        );
        await expectLater(
          store.downloadFromUrl(
            recognizerUri,
            id: 'custom-bad-aux',
            sha256: sha256.convert(fixtureEnglishRecognizer).toString(),
            revision: 'model-revision-1',
            vadUri: vadUri,
            vadSha256: sha256.convert(fixtureVad).toString(),
            tinylidUri: tinylidUri,
          ),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.invalidModelSource,
            ),
          ),
        );
        expect(requests, 4);

        expect(
          (await store.downloadFromUrl(
            recognizerUri.replace(
              queryParameters: {'signature': 'refreshed-token'},
            ),
            id: 'custom-en-fa-v1',
            sha256: sha256.convert(fixtureEnglishRecognizer).toString(),
            revision: 'model-revision-1',
            vadUri: vadUri,
            vadSha256: sha256.convert(fixtureVad).toString(),
            tinylidUri: tinylidUri,
            tinylidSha256: sha256.convert(fixtureTinyLid).toString(),
            tinyparUri: tinyparUri,
            tinyparSha256: sha256.convert(tinypar).toString(),
          )).id,
          model.id,
        );
        expect(requests, 4);

        await expectLater(
          store.downloadFromUrl(
            recognizerUri,
            id: 'custom-en-fa-v1',
            sha256: sha256.convert(fixtureEnglishRecognizer).toString(),
            revision: 'model-revision-2',
            vadUri: vadUri,
            vadSha256: sha256.convert(fixtureVad).toString(),
          ),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelIncompatible,
            ),
          ),
        );
        expect(requests, 4);

        final standaloneTinyPar = await store.downloadFromUrl(
          tinyparUri,
          id: 'custom-tinypar-v1',
          sha256: sha256.convert(tinypar).toString(),
          revision: 'tinypar-revision-1',
          kind: ModelKind.paragraphFormatting,
        );
        expect(standaloneTinyPar.kind, ModelKind.paragraphFormatting);
        expect(standaloneTinyPar.artifacts.map((item) => item.name), [
          'tinypar',
        ]);
        expect(standaloneTinyPar.isInstalled, isTrue);
        expect(standaloneTinyPar.isLoaded, isFalse);
        await store.warmup(standaloneTinyPar);
        expect((await store.get(standaloneTinyPar.id)).isLoaded, isFalse);
        final tinyParLease = await store.acquireForOperation(standaloneTinyPar);
        expect((await store.get(standaloneTinyPar.id)).isLoaded, isTrue);
        await expectLater(
          store.remove(standaloneTinyPar.id),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelInUse,
            ),
          ),
        );
        await tinyParLease.release();
        expect((await store.get(standaloneTinyPar.id)).isLoaded, isFalse);
        expect(requests, 5);

        await store.warmup(model);
        expect(runtime.loadCalls, 1);
        expect(runtime.recognizerBytesAtLoad.single, fixtureEnglishRecognizer);
        expect(runtime.vadBytesAtLoad.single, fixtureVad);
        await store.unload(model);
      } finally {
        await store.dispose();
        final reopenedStorage = await NativeModelStorage.open(
          root: Directory('${root.path}/managed'),
        );
        final reopenedStore = NativeModelStore(
          ownerToken: Object(),
          runtime: _FakeNativeRuntime(),
          storageFactory: () async => reopenedStorage,
        );
        try {
          final persisted = await reopenedStore.get('custom-en-fa-v1');
          expect(persisted.sourceKind, ModelSourceKind.customUrl);
          expect(persisted.revision, 'model-revision-1');
          expect(persisted.artifacts.map((item) => item.name), [
            'recognizer',
            'vad',
            'tinylid',
            'tinypar',
          ]);
          expect(persisted.artifacts.first.sourceUri.query, isEmpty);
        } finally {
          await reopenedStore.dispose();
          await root.delete(recursive: true);
        }
      }
    });

    test(
      'a TinyLID install missing VAD fails locally without a network request',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'tinyasr-missing-lid-vad-',
        );
        final storage = await NativeModelStorage.open(
          root: Directory('${root.path}/managed'),
        );
        var requests = 0;
        final store = NativeModelStore(
          ownerToken: Object(),
          runtime: _FakeNativeRuntime(),
          storageFactory: () async => storage,
          downloader: ModelArtifactDownloader(
            client: MockClient((_) async {
              requests++;
              return http.Response('', 500);
            }),
            temporaryStorageFactory: () async => storage,
          ),
        );
        const missingVADModelId = 'custom-lid-missing-vad';

        try {
          await storage.install(
            NativeManagedModelInstallation(
              id: missingVADModelId,
              sourceKind: ModelSourceKind.customUrl,
              kind: ModelKind.languageIdentification,
              revision: 'without-vad',
              languages: const [],
              artifacts: [
                NativeModelArtifactInput(
                  name: 'tinylid',
                  sha256: sha256.convert(fixtureTinyLid).toString(),
                  bytes: fixtureTinyLid,
                ),
              ],
            ),
          );
          final model = await store.get(missingVADModelId);

          await expectLater(
            store.warmup(model),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.modelCorrupted,
              ),
            ),
          );
          expect(requests, 0);
        } finally {
          await store.dispose();
          await root.delete(recursive: true);
        }
      },
    );

    test('registers memory-backed XFiles and named assets without changing sources', () async {
      final root = await Directory.systemTemp.createTemp(
        'tinyasr-byom-sources-',
      );
      final recognizerBytes = Uint8List.fromList([
        ...'TZF3'.codeUnits,
        1,
        2,
        3,
      ]);
      final vadBytes = Uint8List.fromList([0x08, 0x01, 0x3a, 0x02, 0x08, 0x00]);
      final assets = <String, Uint8List>{
        'custom/recognizer.tzf': recognizerBytes,
        'custom/vad.onnx': vadBytes,
      };
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        final key = const StringCodec().decodeMessage(message!)!;
        final bytes = assets[key];
        return bytes == null ? null : ByteData.sublistView(bytes);
      });
      final storage = await NativeModelStorage.open(root: root);
      final runtime = _FakeNativeRuntime();
      final recognizerInput = _MemoryXFile(recognizerBytes, 'memory.tzf');
      final vadInput = _MemoryXFile(vadBytes, 'memory-vad.onnx');
      final store = NativeModelStore(
        ownerToken: Object(),
        runtime: runtime,
        storageFactory: () async => storage,
      );

      try {
        final memoryModel = await store.load(
          recognizerInput,
          vad: vadInput,
          id: 'memory-byom',
        );
        expect(memoryModel.sourceKind, ModelSourceKind.selectedFile);
        expect(memoryModel.isLoaded, isTrue);
        expect(recognizerBytes, [...'TZF3'.codeUnits, 1, 2, 3]);
        expect(vadBytes, [0x08, 0x01, 0x3a, 0x02, 0x08, 0x00]);
        expect(recognizerInput.readAsBytesCalls, 0);
        expect(vadInput.readAsBytesCalls, 0);

        final assetModel = await store.loadFromAsset(
          'custom/recognizer.tzf',
          vadAssetKey: 'custom/vad.onnx',
          id: 'asset-byom',
        );
        expect(assetModel.sourceKind, ModelSourceKind.asset);
        expect(assetModel.isLoaded, isTrue);
        expect(runtime.loadCalls, 2);
        expect(
          await File('${root.path}/custom/recognizer.tzf').exists(),
          isFalse,
        );
      } finally {
        messenger.setMockMessageHandler('flutter/assets', null);
        await store.dispose();
        await root.delete(recursive: true);
      }
    });

    test(
      'managed install and runtime residency are independent states',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'tinyasr-lifecycle-',
        );
        try {
          final storage = await NativeModelStorage.open(root: root);
          await storage.install(
            NativeManagedModelInstallation(
              id: 'catalog-en',
              sourceKind: ModelSourceKind.catalog,
              kind: ModelKind.recognizer,
              revision: 'api10-r1',
              runtimeCompatibility: 'tinyasr-api-10',
              languages: const ['en'],
              artifacts: [
                _artifact('recognizer', [11, 12]),
                _artifact('vad', [13, 14]),
              ],
            ),
          );
          final runtime = _FakeNativeRuntime();
          final store = NativeModelStore(
            ownerToken: Object(),
            runtime: runtime,
            storageFactory: () async => storage,
          );

          final model = (await store.installed()).single;
          expect(model.isInstalled, isTrue);
          expect(model.isLoaded, isFalse);
          expect(await store.isInstalled(model.id), isTrue);
          await store.warmup(model);
          final loaded = await store.get(model.id);
          expect(loaded.isInstalled, isTrue);
          expect(loaded.isLoaded, isTrue);
          await store.unload(loaded);
          final unloaded = await store.get(model.id);
          expect(unloaded.isInstalled, isTrue);
          expect(unloaded.isLoaded, isFalse);
          expect(runtime.loadCalls, 1);
          expect(runtime.unloadCalls, 1);
          await store.remove(model.id);
          expect(await store.isInstalled(model.id), isFalse);

          for (final (id, kind, artifactName) in [
            ('lid-fa', ModelKind.languageIdentification, 'lid'),
            ('paragraph-fa', ModelKind.paragraphFormatting, 'tinypar'),
          ]) {
            final bytes = Uint8List.fromList([id.length, artifactName.length]);
            await storage.install(
              NativeManagedModelInstallation(
                id: id,
                sourceKind: ModelSourceKind.catalog,
                kind: kind,
                revision: 'api10-$id',
                languages: const ['fa'],
                artifacts: [_artifact(artifactName, bytes)],
              ),
            );
          }
          final auxiliary = await store.installed();
          expect(
            auxiliary.map((model) => model.kind),
            containsAll([
              ModelKind.languageIdentification,
              ModelKind.paragraphFormatting,
            ]),
          );
          for (final model in auxiliary) {
            if (model.kind == ModelKind.recognizer) continue;
            await expectLater(
              store.warmup(model),
              throwsA(
                isA<AsrException>().having(
                  (error) => error.code,
                  'code',
                  AsrExceptionCode.modelCorrupted,
                ),
              ),
            );
          }
          await store.dispose();
        } finally {
          await root.delete(recursive: true);
        }
      },
    );

    test('foreign model handles are rejected before runtime access', () async {
      final root = await Directory.systemTemp.createTemp('tinyasr-lifecycle-');
      try {
        final storage = await NativeModelStorage.open(root: root);
        final firstRuntime = _FakeNativeRuntime();
        final first = NativeModelStore(
          ownerToken: Object(),
          runtime: firstRuntime,
          storageFactory: () async => storage,
        );
        final second = NativeModelStore(
          ownerToken: Object(),
          runtime: _FakeNativeRuntime(),
          storageFactory: () async => storage,
        );
        final recognizer = File('${root.path}/selected.tzf');
        final vad = File('${root.path}/selected-vad.onnx');
        await recognizer.writeAsBytes([21]);
        await vad.writeAsBytes([22]);
        final model = await first.load(
          XFile.fileSystem(path: recognizer.path),
          vad: XFile.fileSystem(path: vad.path),
        );

        await expectLater(
          second.warmup(model),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelNotOwned,
            ),
          ),
        );
        expect(firstRuntime.loadCalls, 1);
        await first.dispose();
        await second.dispose();
      } finally {
        await root.delete(recursive: true);
      }
    });

    test(
      'dispose waits for a leased model and then releases it exactly once',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'tinyasr-lifecycle-',
        );
        try {
          final storage = await NativeModelStorage.open(root: root);
          final runtime = _FakeNativeRuntime();
          final store = NativeModelStore(
            ownerToken: Object(),
            runtime: runtime,
            storageFactory: () async => storage,
          );
          final recognizer = File('${root.path}/selected.tzf');
          final vad = File('${root.path}/selected-vad.onnx');
          await recognizer.writeAsBytes([31]);
          await vad.writeAsBytes([32]);
          final model = await store.load(
            XFile.fileSystem(path: recognizer.path),
            vad: XFile.fileSystem(path: vad.path),
          );
          final lease = await store.acquireForOperation(model);
          var disposed = false;
          final disposal = store.dispose().then((_) => disposed = true);
          await Future<void>.delayed(Duration.zero);
          expect(disposed, isFalse);
          await lease.release();
          await disposal;
          expect(disposed, isTrue);
          expect(runtime.unloadCalls, 1);
        } finally {
          await root.delete(recursive: true);
        }
      },
    );

    test('dispose rejects a model load that is still initializing', () async {
      final root = await Directory.systemTemp.createTemp('tinyasr-lifecycle-');
      try {
        final storage = await NativeModelStorage.open(root: root);
        final loadStarted = Completer<void>();
        final finishLoad = Completer<void>();
        final runtime = _FakeNativeRuntime(
          loadStarted: loadStarted,
          finishLoad: finishLoad,
        );
        final store = NativeModelStore(
          ownerToken: Object(),
          runtime: runtime,
          storageFactory: () async => storage,
        );
        final recognizer = File('${root.path}/selected.tzf');
        final vad = File('${root.path}/selected-vad.onnx');
        await recognizer.writeAsBytes([35]);
        await vad.writeAsBytes([36]);

        final loading = store.load(
          XFile.fileSystem(path: recognizer.path),
          vad: XFile.fileSystem(path: vad.path),
          id: 'initializing',
        );
        await loadStarted.future;
        await expectLater(
          store.get('initializing'),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.resourceBusy,
            ),
          ),
        );
        final disposing = store.dispose();
        finishLoad.complete();
        await expectLater(
          loading,
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.engineDisposed,
            ),
          ),
        );
        await disposing;
        expect(runtime.unloadCalls, 1);
        expect(await recognizer.exists(), isTrue);
        expect(await vad.exists(), isTrue);
      } finally {
        await root.delete(recursive: true);
      }
    });

    test(
      'failed initialization does not register a half-loaded handle',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'tinyasr-lifecycle-',
        );
        try {
          final storage = await NativeModelStorage.open(root: root);
          final store = NativeModelStore(
            ownerToken: Object(),
            runtime: _FakeNativeRuntime(failLoad: true),
            storageFactory: () async => storage,
          );
          final recognizer = File('${root.path}/selected.tzf');
          final vad = File('${root.path}/selected-vad.onnx');
          await recognizer.writeAsBytes([41]);
          await vad.writeAsBytes([42]);

          await expectLater(
            store.load(
              XFile.fileSystem(path: recognizer.path),
              vad: XFile.fileSystem(path: vad.path),
              id: 'failed',
            ),
            throwsA(isA<AsrException>()),
          );
          await expectLater(
            store.get('failed'),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.modelNotInstalled,
              ),
            ),
          );
          expect(await recognizer.exists(), isTrue);
          expect(await vad.exists(), isTrue);
          await store.dispose();
        } finally {
          await root.delete(recursive: true);
        }
      },
    );
  });
}

NativeModelArtifactInput _artifact(String name, List<int> values) {
  final bytes = Uint8List.fromList(values);
  return NativeModelArtifactInput(
    name: name,
    sha256: sha256.convert(bytes).toString(),
    bytes: bytes,
  );
}

final class _MemoryXFile extends FileSystemXFile {
  _MemoryXFile(this._bytes, this._name) : super('/memory/$_name');

  final Uint8List _bytes;
  final String _name;
  int readAsBytesCalls = 0;

  @override
  Future<String?> name() async => _name;

  @override
  Future<int?> length() async => _bytes.length;

  @override
  Stream<Uint8List> openRead([int? start, int? end]) async* {
    final first = start ?? 0;
    final last = end ?? _bytes.length;
    for (var offset = first; offset < last; offset += 2) {
      final chunkEnd = offset + 2 <= last ? offset + 2 : last;
      yield Uint8List.sublistView(_bytes, offset, chunkEnd);
    }
  }

  @override
  Future<Uint8List> readAsBytes() async {
    readAsBytesCalls++;
    return Uint8List.fromList(_bytes);
  }
}

final class _FakeNativeRuntime implements NativeModelRuntime {
  _FakeNativeRuntime({
    this.failLoad = false,
    this.loadStarted,
    this.finishLoad,
  });

  final bool failLoad;
  final Completer<void>? loadStarted;
  final Completer<void>? finishLoad;
  int loadCalls = 0;
  int unloadCalls = 0;
  final List<List<int>> recognizerBytesAtLoad = [];
  final List<List<int>> vadBytesAtLoad = [];
  int _nextHandle = 0;

  @override
  Future<NativeRuntimeModel> load(
    String recognizerPath,
    String vadPath, {
    CancellationToken? cancellation,
  }) async {
    loadCalls++;
    if (failLoad) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'Fixture runtime rejected the model.',
      );
    }
    expect(await File(recognizerPath).exists(), isTrue);
    expect(await File(vadPath).exists(), isTrue);
    recognizerBytesAtLoad.add(await File(recognizerPath).readAsBytes());
    vadBytesAtLoad.add(await File(vadPath).readAsBytes());
    loadStarted?.complete();
    if (finishLoad != null) await finishLoad!.future;
    return NativeRuntimeModel(
      handle: _nextHandle++,
      languages: const ['en', 'uz-Cyrl'],
    );
  }

  @override
  Future<void> unload(NativeRuntimeModel model) async {
    unloadCalls++;
  }

  @override
  Future<NativeRuntimeLanguageModel> loadLanguageModel(
    String tinylidPath,
    String vadPath, {
    CancellationToken? cancellation,
  }) => throw UnimplementedError();

  @override
  Future<void> unloadLanguageModel(NativeRuntimeLanguageModel model) async {}

  @override
  Future<LanguageDetection> detectLanguage(
    NativeRuntimeLanguageModel model,
    Float32List samples, {
    List<String>? candidates,
    CancellationToken? cancellation,
  }) => throw UnimplementedError();

  @override
  Future<LiveTranscriptionSession> beginLiveRecognition(
    NativeRuntimeModel model,
    String language, {
    required bool lowCpu,
    String? context,
    Uint8List? paragraphModel,
  }) => throw UnimplementedError();

  @override
  Future<TranscriptionSession> beginRecognition(
    NativeRuntimeModel model,
    String language, {
    CancellationToken? cancellation,
    String? context,
    Uint8List? paragraphModel,
  }) async => throw StateError('Model lifecycle tests do not recognize audio.');
}
