import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/language/asr_language.dart';
import 'package:flutter_tinyasr/src/model/asr_model.dart';
import 'package:flutter_tinyasr/src/model/catalog/model_catalog.dart';
import 'package:flutter_tinyasr/src/model/download/model_artifact_downloader.dart';
import 'package:flutter_tinyasr/src/model/storage/native_model_storage.dart';
import 'package:flutter_tinyasr/src/runtime/native/native_model_store.dart';
import 'package:flutter_tinyasr/src/transcribe/transcription_session.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'model_catalog_fixtures.dart';

void main() {
  group('Native catalog store', () {
    test(
      'lists offline, explicitly installs, and shares the VAD transfer',
      () async {
        final root = await Directory.systemTemp.createTemp('tinyasr-catalog-');
        final vadRequestStarted = Completer<void>();
        final allowVadResponse = Completer<void>();
        var requests = 0;
        var vadRequests = 0;
        final bytesByPath = {
          '/en.tzf': fixtureEnglishRecognizer,
          '/fr.tzf': fixtureFrenchRecognizer,
          '/vad.onnx': fixtureVad,
        };
        final client = MockClient((request) async {
          requests++;
          expect(request.url.host, 'mirror.example.test');
          if (request.url.path == '/vad.onnx') {
            vadRequests++;
            if (!vadRequestStarted.isCompleted) vadRequestStarted.complete();
            await allowVadResponse.future;
          }
          final bytes = bytesByPath[request.url.path];
          expect(
            bytes,
            isNotNull,
            reason: 'Unexpected artifact URL ${request.url}',
          );
          return http.Response.bytes(bytes!, 200);
        });
        final storage = await NativeModelStorage.open(root: root);
        final runtime = _NoLoadRuntime();
        final store = NativeModelStore(
          ownerToken: Object(),
          runtime: runtime,
          storageFactory: () async => storage,
          catalogFactory: () async =>
              ModelCatalog.parse(fixtureModelCatalogJson()),
          downloader: ModelArtifactDownloader(
            client: client,
            temporaryStorageFactory: () async => storage,
          ),
        );

        try {
          final listed = await store.all();
          expect(listed.map((model) => model.id), ['en-fa', 'fr-de']);
          expect(listed.every((model) => !model.isInstalled), isTrue);
          expect(requests, 0);

          final cancelledBeforeStart = CancellationToken()..cancel();
          await expectLater(
            store.download('en-fa', cancellation: cancelledBeforeStart),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.cancelled,
              ),
            ),
          );
          expect(requests, 0);

          final downloads = Future.wait([
            store.download(
              'en-fa',
              sourceBaseUri: Uri.https('mirror.example.test', '/'),
            ),
            store.download(
              'fr-de',
              sourceBaseUri: Uri.https('mirror.example.test', '/'),
            ),
          ]);
          await vadRequestStarted.future;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          allowVadResponse.complete();
          final models = await downloads;

          expect(models.map((model) => model.id), ['en-fa', 'fr-de']);
          expect(
            models.every((model) => model.isInstalled && !model.isLoaded),
            isTrue,
          );
          expect(vadRequests, 1);
          expect(runtime.loadCalls, 0);
          expect(await store.isInstalled('en-fa'), isTrue);
          expect((await store.installed()).length, 2);
          expect(
            await Directory('${root.path}/downloads').list().isEmpty,
            isTrue,
          );

          final requestCountAfterInstall = requests;
          final repeated = await store.download('en-fa');
          expect(repeated.isInstalled, isTrue);
          expect(requests, requestCountAfterInstall);
        } finally {
          if (!allowVadResponse.isCompleted) allowVadResponse.complete();
          await store.dispose();
          await root.delete(recursive: true);
        }
      },
    );

    test(
      'a failed dependency verification never publishes an install',
      () async {
        final root = await Directory.systemTemp.createTemp('tinyasr-catalog-');
        final client = MockClient((request) async {
          final bytes = request.url.path == '/en.tzf'
              ? fixtureEnglishRecognizer
              : Uint8List.fromList([0, 0, 0, 0]);
          return http.Response.bytes(bytes, 200);
        });
        final storage = await NativeModelStorage.open(root: root);
        final store = NativeModelStore(
          ownerToken: Object(),
          runtime: _NoLoadRuntime(),
          storageFactory: () async => storage,
          catalogFactory: () async =>
              ModelCatalog.parse(fixtureModelCatalogJson()),
          downloader: ModelArtifactDownloader(
            client: client,
            temporaryStorageFactory: () async => storage,
          ),
        );

        try {
          await expectLater(
            store.download('en-fa'),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.modelCorrupted,
              ),
            ),
          );
          expect(await store.isInstalled('en-fa'), isFalse);
          expect(await store.installed(), isEmpty);
          expect(
            (await store.all()).every((model) => !model.isInstalled),
            isTrue,
          );
        } finally {
          await store.dispose();
          await root.delete(recursive: true);
        }
      },
    );

    test(
      'different mirror bases do not share a stalled download operation',
      () async {
        final root = await Directory.systemTemp.createTemp('tinyasr-catalog-');
        final slowRequestStarted = Completer<void>();
        final allowSlowResponse = Completer<void>();
        var fastRequests = 0;
        final bytesByPath = {
          '/en.tzf': fixtureEnglishRecognizer,
          '/vad.onnx': fixtureVad,
        };
        final client = MockClient((request) async {
          if (request.url.host == 'slow.example.test') {
            if (!slowRequestStarted.isCompleted) {
              slowRequestStarted.complete();
            }
            await allowSlowResponse.future;
          } else {
            expect(request.url.host, 'fast.example.test');
            fastRequests++;
          }
          return http.Response.bytes(bytesByPath[request.url.path]!, 200);
        });
        final storage = await NativeModelStorage.open(root: root);
        final store = NativeModelStore(
          ownerToken: Object(),
          runtime: _NoLoadRuntime(),
          storageFactory: () async => storage,
          catalogFactory: () async =>
              ModelCatalog.parse(fixtureModelCatalogJson()),
          downloader: ModelArtifactDownloader(
            client: client,
            temporaryStorageFactory: () async => storage,
          ),
        );

        try {
          final slowDownload = store.download(
            'en-fa',
            sourceBaseUri: Uri.https('slow.example.test', '/'),
          );
          await slowRequestStarted.future;
          final fastModel = await store
              .download(
                'en-fa',
                sourceBaseUri: Uri.https('fast.example.test', '/'),
              )
              .timeout(const Duration(seconds: 2));

          expect(fastModel.isInstalled, isTrue);
          expect(fastRequests, 2);
          allowSlowResponse.complete();
          expect((await slowDownload).isInstalled, isTrue);
        } finally {
          if (!allowSlowResponse.isCompleted) allowSlowResponse.complete();
          await store.dispose();
          await root.delete(recursive: true);
        }
      },
    );

    test(
      'repairs a same-revision install missing a catalog dependency',
      () async {
        final root = await Directory.systemTemp.createTemp('tinyasr-catalog-');
        final catalog = ModelCatalog.parse(fixtureModelCatalogJson());
        final entry = catalog['en-fa']!;
        final recognizer = entry.artifacts.singleWhere(
          (binding) => binding.installName == 'recognizer',
        );
        final storage = await NativeModelStorage.open(root: root);
        await storage.install(
          NativeManagedModelInstallation(
            id: entry.id,
            sourceKind: ModelSourceKind.catalog,
            kind: entry.kind,
            revision: entry.revision,
            runtimeCompatibility: entry.runtimeCompatibility,
            languages: entry.languages,
            artifacts: [
              NativeModelArtifactInput(
                name: recognizer.installName,
                sha256: recognizer.artifact.installedSha256,
                bytes: fixtureEnglishRecognizer,
              ),
            ],
          ),
        );
        var requests = 0;
        final bytesByPath = {
          '/en.tzf': fixtureEnglishRecognizer,
          '/vad.onnx': fixtureVad,
        };
        final store = NativeModelStore(
          ownerToken: Object(),
          runtime: _NoLoadRuntime(),
          storageFactory: () async => storage,
          catalogFactory: () async => catalog,
          downloader: ModelArtifactDownloader(
            client: MockClient((request) async {
              requests++;
              return http.Response.bytes(bytesByPath[request.url.path]!, 200);
            }),
            temporaryStorageFactory: () async => storage,
          ),
        );

        try {
          expect(
            (await store.all())
                .singleWhere((model) => model.id == 'en-fa')
                .isInstalled,
            isFalse,
          );
          expect(await store.isInstalled('en-fa'), isFalse);
          expect(
            (await store.installed()).any((model) => model.id == 'en-fa'),
            isFalse,
          );

          final repaired = await store.download('en-fa');
          expect(repaired.isInstalled, isTrue);
          expect(requests, 2);
        } finally {
          await store.dispose();
          await root.delete(recursive: true);
        }
      },
    );

    test(
      'a catalog revision update keeps the prior install identifiable',
      () async {
        final root = await Directory.systemTemp.createTemp('tinyasr-catalog-');
        final bytesByPath = {
          '/en.tzf': fixtureEnglishRecognizer,
          '/fr.tzf': fixtureFrenchRecognizer,
          '/vad.onnx': fixtureVad,
        };
        final firstStorage = await NativeModelStorage.open(root: root);
        final firstStore = NativeModelStore(
          ownerToken: Object(),
          runtime: _NoLoadRuntime(),
          storageFactory: () async => firstStorage,
          catalogFactory: () async =>
              ModelCatalog.parse(fixtureModelCatalogJson()),
          downloader: ModelArtifactDownloader(
            client: MockClient(
              (request) async =>
                  http.Response.bytes(bytesByPath[request.url.path]!, 200),
            ),
            temporaryStorageFactory: () async => firstStorage,
          ),
        );

        try {
          await firstStore.download('en-fa');
        } finally {
          await firstStore.dispose();
        }

        final updatedStorage = await NativeModelStorage.open(root: root);
        final updatedStore = NativeModelStore(
          ownerToken: Object(),
          runtime: _NoLoadRuntime(),
          storageFactory: () async => updatedStorage,
          catalogFactory: () async => ModelCatalog.parse(
            fixtureModelCatalogJson(
              revisionSuffix: 'r2',
              englishLanguage: 'en-us',
            ),
          ),
          downloader: ModelArtifactDownloader(
            client: MockClient(
              (request) async =>
                  http.Response.bytes(bytesByPath[request.url.path]!, 200),
            ),
            temporaryStorageFactory: () async => updatedStorage,
          ),
        );

        try {
          final installedBeforeUpdate = (await updatedStore.installed())
              .singleWhere((model) => model.id == 'en-fa');
          expect(installedBeforeUpdate.revision, 'fixture-en-fa-r1');
          expect(installedBeforeUpdate.languages, ['en']);
          expect(installedBeforeUpdate.isInstalled, isTrue);

          final latest = (await updatedStore.all()).singleWhere(
            (model) => model.id == 'en-fa',
          );
          expect(latest.revision, 'fixture-en-fa-r2');
          expect(latest.languages, ['en-us']);
          expect(latest.isInstalled, isFalse);

          final upgraded = await updatedStore.download('en-fa');
          expect(upgraded.revision, 'fixture-en-fa-r2');
          expect(upgraded.languages, ['en-us']);
          expect(upgraded.isInstalled, isTrue);
        } finally {
          await updatedStore.dispose();
          await root.delete(recursive: true);
        }
      },
    );
  });
}

final class _NoLoadRuntime implements NativeModelRuntime {
  int loadCalls = 0;

  @override
  Future<NativeRuntimeModel> load(
    String recognizerPath,
    String vadPath, {
    CancellationToken? cancellation,
  }) async {
    loadCalls++;
    throw StateError('Catalog download must not load a model.');
  }

  @override
  Future<void> unload(NativeRuntimeModel model) async {}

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
  }) async =>
      throw StateError('Catalog download tests do not recognize audio.');
}
