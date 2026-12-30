@TestOn('browser')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/model/asr_model.dart';
import 'package:flutter_tinyasr/src/model/catalog/model_catalog.dart';
import 'package:flutter_tinyasr/src/model/download/model_artifact_downloader.dart';
import 'package:flutter_tinyasr/src/model/storage/browser_model_storage.dart';
import 'package:flutter_tinyasr/src/runtime/web/web_model_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'model_catalog_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Web catalog store', () {
    test(
      'an uninstalled catalog TinyPar fails before worker initialization',
      () async {
        final storage = await BrowserModelStorage.open(
          preference: BrowserStoragePreference.indexedDbForTesting,
        );
        var workerStarts = 0;
        final store = WebModelStore(
          ownerToken: Object(),
          storageFactory: () async => storage,
          catalogFactory: () async => ModelCatalog.parse(
            fixtureModelCatalogJson(includeParagraphFormatting: true),
          ),
          workerFactory: () async {
            workerStarts++;
            throw StateError(
              'A missing TinyPar must fail before worker startup.',
            );
          },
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
          expect(workerStarts, 0);
          expect((await store.get(paragraphModel.id)).isInstalled, isFalse);
        } finally {
          await store.dispose();
        }
      },
    );

    test(
      'installs a verified custom model pair and persists its provenance',
      () async {
        final id = 'custom-web-${DateTime.now().microsecondsSinceEpoch}';
        final tinypar = Uint8List.fromList([...'TPAR4'.codeUnits, 0, 0, 0, 0]);
        final responses = <String, Uint8List>{
          '/recognizer.tzf': fixtureEnglishRecognizer,
          '/vad.onnx': fixtureVad,
          '/tinylid.bin': fixtureTinyLid,
          '/tinypar.bin': tinypar,
        };
        var requests = 0;
        final storage = await BrowserModelStorage.open(
          preference: BrowserStoragePreference.indexedDbForTesting,
        );
        final store = WebModelStore(
          ownerToken: Object(),
          storageFactory: () async => storage,
          catalogFactory: () async =>
              ModelCatalog.parse(fixtureModelCatalogJson()),
          workerFactory: () async => throw StateError(
            'Installing a custom model must not initialize a Web worker.',
          ),
          downloader: ModelArtifactDownloader(
            client: MockClient((request) async {
              requests++;
              return http.Response.bytes(responses[request.url.path]!, 200);
            }),
            temporaryStorageFactory: () async => storage,
          ),
        );
        var storeDisposed = false;

        try {
          final recognizerUri = Uri.https(
            'models.example.test',
            '/recognizer.tzf',
            {'signature': 'private-token'},
          );
          final vadUri = Uri.https('models.example.test', '/vad.onnx');
          final tinylidUri = Uri.https('models.example.test', '/tinylid.bin');
          final tinyparUri = Uri.https('models.example.test', '/tinypar.bin');
          final installed = await store.downloadFromUrl(
            recognizerUri,
            id: id,
            sha256: sha256.convert(fixtureEnglishRecognizer).toString(),
            revision: 'web-revision-1',
            vadUri: vadUri,
            vadSha256: sha256.convert(fixtureVad).toString(),
            tinylidUri: tinylidUri,
            tinylidSha256: sha256.convert(fixtureTinyLid).toString(),
            tinyparUri: tinyparUri,
            tinyparSha256: sha256.convert(tinypar).toString(),
          );
          expect(installed.sourceKind, ModelSourceKind.customUrl);
          expect(installed.isInstalled, isTrue);
          expect(installed.isLoaded, isFalse);
          expect(installed.artifacts.map((item) => item.name), [
            'recognizer',
            'vad',
            'tinylid',
            'tinypar',
          ]);
          expect(requests, 4);

          final standaloneTinyPar = await store.downloadFromUrl(
            tinyparUri,
            id: 'custom-$id-tinypar',
            sha256: sha256.convert(tinypar).toString(),
            revision: 'web-tinypar-revision-1',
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
          final tinyParLease = await store.acquireForOperation(
            standaloneTinyPar,
          );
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
          await store.remove(standaloneTinyPar.id);

          await store.dispose();
          storeDisposed = true;
          final reopenedStorage = await BrowserModelStorage.open(
            preference: BrowserStoragePreference.indexedDbForTesting,
          );
          final reopenedStore = WebModelStore(
            ownerToken: Object(),
            storageFactory: () async => reopenedStorage,
            catalogFactory: () async =>
                ModelCatalog.parse(fixtureModelCatalogJson()),
            workerFactory: () async => throw StateError(
              'Reading a custom install must not initialize a Web worker.',
            ),
          );
          try {
            final persisted = await reopenedStore.get(id);
            expect(persisted.sourceKind, ModelSourceKind.customUrl);
            expect(persisted.revision, 'web-revision-1');
            expect(persisted.artifacts.map((item) => item.name), [
              'recognizer',
              'vad',
              'tinylid',
              'tinypar',
            ]);
            expect(persisted.artifacts.first.sourceUri.query, isEmpty);
            expect(await reopenedStore.isInstalled(id), isTrue);
            await reopenedStore.remove(id);
            expect(await reopenedStore.isInstalled(id), isFalse);
          } finally {
            await reopenedStore.dispose();
          }
        } finally {
          if (!storeDisposed) await store.dispose();
        }
      },
    );

    test(
      'a TinyLID install missing VAD fails locally without a network request',
      () async {
        final id = 'missing-lid-vad-${DateTime.now().microsecondsSinceEpoch}';
        final storage = await BrowserModelStorage.open(
          preference: BrowserStoragePreference.indexedDbForTesting,
        );
        var requests = 0;
        final store = WebModelStore(
          ownerToken: Object(),
          storageFactory: () async => storage,
          catalogFactory: () async =>
              ModelCatalog.parse(fixtureModelCatalogJson()),
          workerFactory: () async => throw StateError(
            'An incomplete TinyLID install must fail before worker initialization.',
          ),
          downloader: ModelArtifactDownloader(
            client: MockClient((_) async {
              requests++;
              return http.Response('', 500);
            }),
            temporaryStorageFactory: () async => storage,
          ),
        );

        try {
          await storage.install(
            BrowserModelInstallation(
              id: id,
              sourceKind: ModelSourceKind.customUrl,
              kind: ModelKind.languageIdentification,
              languages: const [],
              revision: 'without-vad',
              artifacts: [
                BrowserModelArtifactInput(
                  name: 'tinylid',
                  sha256: sha256.convert(fixtureTinyLid).toString(),
                  bytes: fixtureTinyLid,
                ),
              ],
            ),
          );
          await expectLater(
            store.get(id),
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
          try {
            await store.remove(id);
          } finally {
            await store.dispose();
          }
        }
      },
    );

    test('keeps an older installed auxiliary model inspectable after catalog update', () async {
      final modelPrefix = 'auxiliary-${DateTime.now().microsecondsSinceEpoch}-';
      final modelId = '${modelPrefix}tinylid';
      final oldCatalog = ModelCatalog.parse(
        fixtureModelCatalogJson(
          modelIdPrefix: modelPrefix,
          includeAuxiliary: true,
        ),
      );
      final oldEntry = oldCatalog[modelId]!;
      final storage = await BrowserModelStorage.open(
        preference: BrowserStoragePreference.indexedDbForTesting,
      );
      await storage.install(
        BrowserModelInstallation(
          id: oldEntry.id,
          sourceKind: ModelSourceKind.catalog,
          kind: oldEntry.kind,
          languages: oldEntry.languages,
          revision: oldEntry.revision,
          runtimeCompatibility: oldEntry.runtimeCompatibility,
          artifacts: [
            for (final binding in oldEntry.artifacts)
              BrowserModelArtifactInput(
                name: binding.installName,
                sha256: binding.artifact.installedSha256,
                bytes: fixtureArtifactBytes[binding.id]!,
              ),
          ],
        ),
      );
      final store = WebModelStore(
        ownerToken: Object(),
        storageFactory: () async => storage,
        catalogFactory: () async => ModelCatalog.parse(
          fixtureModelCatalogJson(
            modelIdPrefix: modelPrefix,
            revisionSuffix: 'r2',
            includeAuxiliary: true,
          ),
        ),
      );

      try {
        final installed = (await store.installed()).singleWhere(
          (model) => model.id == modelId,
        );
        expect(installed.kind, ModelKind.languageIdentification);
        expect(installed.revision, oldEntry.revision);
        expect(installed.languages, ['en', 'fa']);
        expect(installed.isInstalled, isTrue);
        final current = await store.get(modelId);
        expect(current.revision, 'fixture-$modelId-r2');
        expect(current.isInstalled, isFalse);
      } finally {
        try {
          await storage.remove(modelId);
        } finally {
          await store.dispose();
        }
      }
    });

    test(
      'repairs a same-revision install missing a catalog dependency',
      () async {
        final modelPrefix = 'partial-${DateTime.now().microsecondsSinceEpoch}-';
        final modelId = '${modelPrefix}en-fa';
        final catalog = ModelCatalog.parse(
          fixtureModelCatalogJson(modelIdPrefix: modelPrefix),
        );
        final entry = catalog[modelId]!;
        final recognizer = entry.artifacts.singleWhere(
          (binding) => binding.installName == 'recognizer',
        );
        final storage = await BrowserModelStorage.open(
          preference: BrowserStoragePreference.indexedDbForTesting,
        );
        await storage.install(
          BrowserModelInstallation(
            id: entry.id,
            sourceKind: ModelSourceKind.catalog,
            kind: entry.kind,
            languages: entry.languages,
            revision: entry.revision,
            runtimeCompatibility: entry.runtimeCompatibility,
            artifacts: [
              BrowserModelArtifactInput(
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
        final store = WebModelStore(
          ownerToken: Object(),
          storageFactory: () async => storage,
          workerFactory: () async => throw StateError(
            'Catalog download must not initialize a Web worker.',
          ),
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
                .singleWhere((model) => model.id == modelId)
                .isInstalled,
            isFalse,
          );
          expect(await store.isInstalled(modelId), isFalse);
          expect(
            (await store.installed()).any((model) => model.id == modelId),
            isFalse,
          );

          final repaired = await store.download(modelId);
          expect(repaired.isInstalled, isTrue);
          expect(requests, 2);
        } finally {
          try {
            await storage.remove(modelId);
          } finally {
            await store.dispose();
          }
        }
      },
    );

    test(
      'different mirror bases do not share a stalled download operation',
      () async {
        final modelPrefix = 'mirror-${DateTime.now().microsecondsSinceEpoch}-';
        final modelId = '${modelPrefix}en-fa';
        final slowRequestStarted = Completer<void>();
        final allowSlowResponse = Completer<void>();
        var fastRequests = 0;
        final bytesByPath = {
          '/en.tzf': fixtureEnglishRecognizer,
          '/vad.onnx': fixtureVad,
        };
        final storage = await BrowserModelStorage.open(
          preference: BrowserStoragePreference.indexedDbForTesting,
        );
        final store = WebModelStore(
          ownerToken: Object(),
          storageFactory: () async => storage,
          workerFactory: () async => throw StateError(
            'Catalog download must not initialize a Web worker.',
          ),
          catalogFactory: () async => ModelCatalog.parse(
            fixtureModelCatalogJson(modelIdPrefix: modelPrefix),
          ),
          downloader: ModelArtifactDownloader(
            client: MockClient((request) async {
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
            }),
            temporaryStorageFactory: () async => storage,
          ),
        );

        try {
          final slowDownload = store.download(
            modelId,
            sourceBaseUri: Uri.https('slow.example.test', '/'),
          );
          await slowRequestStarted.future;
          final fastModel = await store
              .download(
                modelId,
                sourceBaseUri: Uri.https('fast.example.test', '/'),
              )
              .timeout(const Duration(seconds: 2));

          expect(fastModel.isInstalled, isTrue);
          expect(fastRequests, 2);
          allowSlowResponse.complete();
          expect((await slowDownload).isInstalled, isTrue);
        } finally {
          if (!allowSlowResponse.isCompleted) allowSlowResponse.complete();
          try {
            await storage.remove(modelId);
          } finally {
            await store.dispose();
          }
        }
      },
    );

    test('lists offline, explicitly installs, coalesces shared VAD and detects eviction', () async {
      final modelPrefix = 'browser-${DateTime.now().microsecondsSinceEpoch}-';
      final modelIds = ['${modelPrefix}en-fa', '${modelPrefix}fr-de'];
      final storage = await BrowserModelStorage.open(
        preference: BrowserStoragePreference.indexedDbForTesting,
      );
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
      final store = WebModelStore(
        ownerToken: Object(),
        storageFactory: () async => storage,
        workerFactory: () async => throw StateError(
          'Catalog download must not initialize a Web worker.',
        ),
        catalogFactory: () async => ModelCatalog.parse(
          fixtureModelCatalogJson(modelIdPrefix: modelPrefix),
        ),
        downloader: ModelArtifactDownloader(
          client: client,
          temporaryStorageFactory: () async => storage,
        ),
      );

      try {
        final listed = await store.all();
        expect(listed.map((model) => model.id), modelIds);
        expect(listed.every((model) => !model.isInstalled), isTrue);
        expect(requests, 0);

        final cancelledBeforeStart = CancellationToken()..cancel();
        await expectLater(
          store.download(modelIds[0], cancellation: cancelledBeforeStart),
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
          store.download(modelIds[0]),
          store.download(modelIds[1]),
        ]);
        await vadRequestStarted.future;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        allowVadResponse.complete();
        final models = await downloads;

        expect(models.map((model) => model.id), modelIds);
        expect(
          models.every((model) => model.isInstalled && !model.isLoaded),
          isTrue,
        );
        expect(vadRequests, 1);
        expect(await store.isInstalled(modelIds[0]), isTrue);
        expect((await store.installed()).length, 2);

        final requestCountAfterInstall = requests;
        final repeated = await store.download(modelIds[0]);
        expect(repeated.isInstalled, isTrue);
        expect(requests, requestCountAfterInstall);

        final updatedStorage = await BrowserModelStorage.open(
          preference: BrowserStoragePreference.indexedDbForTesting,
        );
        final updatedStore = WebModelStore(
          ownerToken: Object(),
          storageFactory: () async => updatedStorage,
          workerFactory: () async => throw StateError(
            'Catalog download must not initialize a Web worker.',
          ),
          catalogFactory: () async => ModelCatalog.parse(
            fixtureModelCatalogJson(
              modelIdPrefix: modelPrefix,
              revisionSuffix: 'r2',
              englishLanguage: 'en-us',
            ),
          ),
          downloader: ModelArtifactDownloader(
            client: MockClient((request) async {
              return http.Response.bytes(bytesByPath[request.url.path]!, 200);
            }),
            temporaryStorageFactory: () async => updatedStorage,
          ),
        );
        try {
          final previous = (await updatedStore.installed()).singleWhere(
            (model) => model.id == modelIds[0],
          );
          expect(previous.revision, 'fixture-${modelIds[0]}-r1');
          expect(previous.languages, ['en']);
          expect(previous.isInstalled, isTrue);

          final current = (await updatedStore.all()).singleWhere(
            (model) => model.id == modelIds[0],
          );
          expect(current.revision, 'fixture-${modelIds[0]}-r2');
          expect(current.languages, ['en-us']);
          expect(current.isInstalled, isFalse);

          final upgraded = await updatedStore.download(modelIds[0]);
          expect(upgraded.revision, 'fixture-${modelIds[0]}-r2');
          expect(upgraded.languages, ['en-us']);
          expect(upgraded.isInstalled, isTrue);
        } finally {
          await updatedStore.dispose();
        }

        expect((await store.get(modelIds[0])).isInstalled, isFalse);
        await expectLater(
          store.warmup(models[0]),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelNotInstalled,
            ),
          ),
        );

        final requestCountBeforeEviction = requests;
        final installedVad = (await storage.manifest(modelIds[0]))!.artifacts
            .singleWhere((artifact) => artifact.name == 'vad');
        await storage.evictArtifactForTesting(installedVad.sha256);
        expect(await store.isInstalled(modelIds[0]), isFalse);
        expect((await store.get(modelIds[0])).isInstalled, isFalse);
        expect(requests, requestCountBeforeEviction);
      } finally {
        if (!allowVadResponse.isCompleted) allowVadResponse.complete();
        for (final id in modelIds) {
          try {
            await storage.remove(id);
          } on Object {
            // The eviction check may already have removed the invalid row.
          }
        }
        await store.dispose();
      }
    });

    test(
      'a simulated browser quota failure does not publish an install',
      () async {
        final modelPrefix = 'quota-${DateTime.now().microsecondsSinceEpoch}-';
        final modelId = '${modelPrefix}en-fa';
        final storage = await BrowserModelStorage.open(
          preference: BrowserStoragePreference.indexedDbForTesting,
          faultInjector: (boundary, artifactIndex) async {
            if (boundary == BrowserStorageWriteBoundary.afterArtifactWrite &&
                artifactIndex == 0) {
              throw StateError('QuotaExceededError');
            }
          },
        );
        final bytesByPath = {
          '/en.tzf': fixtureEnglishRecognizer,
          '/vad.onnx': fixtureVad,
        };
        final client = MockClient((request) async {
          return http.Response.bytes(bytesByPath[request.url.path]!, 200);
        });
        final store = WebModelStore(
          ownerToken: Object(),
          storageFactory: () async => storage,
          workerFactory: () async => throw StateError(
            'Catalog download must not initialize a Web worker.',
          ),
          catalogFactory: () async => ModelCatalog.parse(
            fixtureModelCatalogJson(modelIdPrefix: modelPrefix),
          ),
          downloader: ModelArtifactDownloader(
            client: client,
            temporaryStorageFactory: () async => storage,
          ),
        );

        try {
          await expectLater(
            store.download(modelId),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.insufficientStorage,
              ),
            ),
          );
          expect(await storage.manifest(modelId), isNull);
          expect(await store.isInstalled(modelId), isFalse);
        } finally {
          await store.dispose();
        }
      },
    );
  });
}
