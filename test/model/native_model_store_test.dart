import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cross_file/cross_file.dart';
import 'package:cross_file_io/cross_file_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/model/asr_model.dart';
import 'package:flutter_tinyasr/src/model/storage/native_model_storage.dart';
import 'package:flutter_tinyasr/src/runtime/native/native_model_store.dart';
import 'package:flutter_tinyasr/src/transcribe/transcription_session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  CrossFileIO.registerWith();

  group('Native model lifecycle', () {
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
                  AsrExceptionCode.runtimeUnavailable,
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
  Future<LiveTranscriptionSession> beginLiveRecognition(
    NativeRuntimeModel model,
    String language, {
    required bool lowCpu,
  }) => throw UnimplementedError();

  @override
  Future<TranscriptionSession> beginRecognition(
    NativeRuntimeModel model,
    String language, {
    CancellationToken? cancellation,
  }) async => throw StateError('Model lifecycle tests do not recognize audio.');
}
