import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/model/asr_model.dart';
import 'package:flutter_tinyasr/src/model/catalog/model_catalog.dart';
import 'package:flutter_tinyasr/src/model/download/model_artifact_downloader.dart';
import 'package:flutter_tinyasr/src/model/storage/native_model_storage.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript.dart';
import 'package:http/http.dart' as http;

void main() {
  group('Model artifact downloader', () {
    test('artifact provenance omits signed URL query data', () {
      final sourceUri = Uri.https('models.example.test', '/model.tzf', {
        'signature': 'private-token',
      });
      final artifact = AsrModelArtifact(
        name: 'recognizer',
        sourceUri: sourceUri,
        compression: ModelCompression.none,
        sourceSha256: sha256.convert([1, 2, 3]).toString(),
        sourceSizeBytes: 3,
        installedSha256: sha256.convert([4, 5, 6]).toString(),
        installedSizeBytes: 3,
        format: 'TZF3',
      );

      final serialized = artifact.toJson();
      expect(serialized['sourceUri'], 'https://models.example.test/model.tzf');
      expect(
        () => AsrModelArtifact.fromJson({
          ...serialized,
          'sourceUri': sourceUri.toString(),
        }),
        throwsFormatException,
      );
      expect(
        AsrModelArtifact.fromJson(serialized).sourceUri,
        Uri.https('models.example.test', '/model.tzf'),
      );
    });

    test(
      'verifies a real pinned VAD catalog artifact',
      () async {
        final directory = Platform.environment['TINYASR_CATALOG_FIXTURE_DIR']!;
        final catalog = ModelCatalog.parse(
          await File('assets/model_catalog/v1.json').readAsString(),
        );
        final artifact = catalog['en-fa']!.artifacts
            .singleWhere((binding) => binding.installName == 'vad')
            .artifact;
        final source = await File('$directory/silero_vad.onnx.gz')
            .readAsBytes();
        final temporaryRoot = await Directory.systemTemp.createTemp(
          'tinyasr-downloader-verified-',
        );
        final temporaryStorage = await NativeModelStorage.open(
          root: temporaryRoot,
        );
        final client = _FunctionClient((request) async {
          expect(request.url, artifact.sourceUri);
          return _response([source]);
        });
        final downloader = ModelArtifactDownloader(
          client: client,
          temporaryStorageFactory: () async => temporaryStorage,
        );

        try {
          final downloaded = await downloader.download(artifact);

          expect(downloaded.sourceSizeBytes, artifact.sourceSizeBytes);
          expect(downloaded.installedSha256, artifact.installedSha256);
          expect(downloaded.bytes.length, artifact.installedSizeBytes);
          expect(
            await Directory('${temporaryRoot.path}/downloads').list().isEmpty,
            isTrue,
          );
        } finally {
          await downloader.close();
          await temporaryStorage.close();
          await temporaryRoot.delete(recursive: true);
        }
      },
      skip: Platform.environment['TINYASR_CATALOG_FIXTURE_DIR'] == null
          ? 'Set TINYASR_CATALOG_FIXTURE_DIR to verified pinned artifacts.'
          : false,
    );

    test(
      'downloads one pinned VAD artifact from its HTTPS source',
      () async {
        final catalog = ModelCatalog.parse(
          await File('assets/model_catalog/v1.json').readAsString(),
        );
        final artifact = catalog['en-fa']!.artifacts
            .singleWhere((binding) => binding.installName == 'vad')
            .artifact;
        final temporaryRoot = await Directory.systemTemp.createTemp(
          'tinyasr-downloader-network-',
        );
        final temporaryStorage = await NativeModelStorage.open(
          root: temporaryRoot,
        );
        final downloader = ModelArtifactDownloader(
          temporaryStorageFactory: () async => temporaryStorage,
        );

        try {
          final downloaded = await downloader
              .download(artifact)
              .timeout(const Duration(seconds: 90));

          expect(downloaded.sourceSizeBytes, artifact.sourceSizeBytes);
          expect(downloaded.installedSha256, artifact.installedSha256);
          expect(downloaded.bytes.length, artifact.installedSizeBytes);
          expect(
            await Directory('${temporaryRoot.path}/downloads').list().isEmpty,
            isTrue,
          );
        } finally {
          await downloader.close();
          await temporaryStorage.close();
          await temporaryRoot.delete(recursive: true);
        }
      },
      skip: Platform.environment['TINYASR_CATALOG_NETWORK_SMOKE'] != '1'
          ? 'Set TINYASR_CATALOG_NETWORK_SMOKE=1 for the pinned HTTPS smoke.'
          : false,
    );

    test(
      'verifies compressed and installed bytes and reports each phase',
      () async {
        final installed = _tzfFixture();
        final source = Uint8List.fromList(gzip.encode(installed));
        final client = _FunctionClient((request) async {
          expect(request.url.scheme, 'https');
          return _response([source.sublist(0, 3), source.sublist(3)]);
        });
        final downloader = ModelArtifactDownloader(client: client);
        final progress = <DownloadProgress>[];

        final result = await downloader.download(
          _artifact(source, installed),
          onProgress: progress.add,
        );

        expect(result.bytes, installed);
        expect(result.sourceSizeBytes, source.length);
        expect(result.installedSha256, sha256.convert(installed).toString());
        expect(progress.map((item) => item.phase).toSet(), {
          DownloadPhase.downloading,
          DownloadPhase.verifying,
          DownloadPhase.extracting,
        });
        expect(
          progress
              .where((item) => item.phase == DownloadPhase.downloading)
              .last
              .fraction,
          1,
        );
        await downloader.close();
      },
    );

    test('unknown response length remains unknown in progress', () async {
      final installed = _tzfFixture();
      final source = Uint8List.fromList(gzip.encode(installed));
      final client = _FunctionClient((_) async => _response([source]));
      final downloader = ModelArtifactDownloader(client: client);
      final progress = <DownloadProgress>[];

      await downloader.download(
        _artifact(source, installed, declaredSourceSize: 0),
        onProgress: progress.add,
      );

      final downloaded = progress.firstWhere(
        (item) => item.phase == DownloadPhase.downloading,
      );
      expect(downloaded.totalBytes, isNull);
      expect(downloaded.fraction, isNull);
      await downloader.close();
    });

    test(
      'validates custom model roles and records observed source metadata',
      () async {
        final recognizer = _tzfFixture();
        final vad = Uint8List.fromList([0x08, 0x01, 0x3a, 0x02, 0x08, 0x00]);
        final recognizerSource = Uint8List.fromList(gzip.encode(recognizer));
        final vadSource = Uint8List.fromList(gzip.encode(vad));
        final recognizerUri = Uri.https(
          'custom.example.test',
          '/recognizer.tzf',
          {'signature': 'private-token'},
        );
        final vadUri = Uri.https('custom.example.test', '/vad.onnx.gz');
        final client = _FunctionClient((request) async {
          if (request.url.path == '/recognizer.tzf') {
            expect(request.url.queryParameters['signature'], 'private-token');
            return _response([recognizerSource]);
          }
          expect(request.url, vadUri);
          return _response([vadSource]);
        });
        final downloader = ModelArtifactDownloader(client: client);

        final downloadedRecognizer = await downloader.downloadCustom(
          recognizerUri,
          name: 'recognizer',
          sourceSha256: sha256.convert(recognizerSource).toString(),
          compression: ModelCompression.gzip,
        );
        final downloadedVad = await downloader.downloadCustom(
          vadUri,
          name: 'vad',
          sourceSha256: sha256.convert(vadSource).toString(),
          compression: ModelCompression.gzip,
          completedBytes: downloadedRecognizer.sourceSizeBytes,
        );

        expect(downloadedRecognizer.bytes, recognizer);
        expect(
          downloadedRecognizer.descriptor.sourceUri,
          Uri.https('custom.example.test', '/recognizer.tzf'),
        );
        expect(
          downloadedRecognizer.descriptor.sourceSizeBytes,
          recognizerSource.length,
        );
        expect(
          downloadedRecognizer.descriptor.compression,
          ModelCompression.gzip,
        );
        expect(downloadedRecognizer.descriptor.format, 'TZF3');
        expect(
          downloadedRecognizer.descriptor.installedSha256,
          sha256.convert(recognizer).toString(),
        );
        expect(downloadedVad.bytes, vad);
        expect(
          downloadedVad.descriptor.format,
          'ONNX ModelProto; exact version not encoded',
        );
        await downloader.close();
      },
    );

    test('rejects custom URL, checksum and model-format failures', () async {
      final bytes = _tzfFixture();
      final client = _FunctionClient((_) async => _response([bytes]));
      final downloader = ModelArtifactDownloader(client: client);
      final digest = sha256.convert(bytes).toString();

      await expectLater(
        downloader.downloadCustom(
          Uri.http('custom.example.test', '/recognizer.tzf'),
          name: 'recognizer',
          sourceSha256: digest,
        ),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.invalidModelSource,
          ),
        ),
      );
      await expectLater(
        downloader.downloadCustom(
          Uri.https('custom.example.test', '/recognizer.tzf'),
          name: 'recognizer',
          sourceSha256: List.filled(64, '0').join(),
        ),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.modelCorrupted,
          ),
        ),
      );
      await expectLater(
        downloader.downloadCustom(
          Uri.https('custom.example.test', '/not-vad.onnx'),
          name: 'vad',
          sourceSha256: digest,
        ),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.modelCorrupted,
          ),
        ),
      );
      await downloader.close();
    });

    test('uses only an explicit safe HTTPS mirror base', () async {
      final installed = _tzfFixture();
      final source = Uint8List.fromList(gzip.encode(installed));
      final client = _FunctionClient((request) async {
        expect(request.url, Uri.https('mirror.example.test', '/cache/model'));
        return _response([source]);
      });
      final downloader = ModelArtifactDownloader(client: client);
      final result = await downloader.download(
        _artifact(source, installed),
        sourceBaseUri: Uri.https('mirror.example.test', '/cache/'),
      );
      expect(result.bytes, installed);
      await downloader.close();

      final invalidClient = _FunctionClient((_) async {
        fail('An invalid mirror must not start a request.');
      });
      final invalidDownloader = ModelArtifactDownloader(client: invalidClient);
      await expectLater(
        invalidDownloader.download(
          _artifact(source, installed),
          sourceBaseUri: Uri.http('mirror.example.test', '/cache/'),
        ),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.invalidModelSource,
          ),
        ),
      );
      await invalidDownloader.close();
    });

    test(
      'rejects HTTP failure, truncated content and incorrect digests',
      () async {
        final installed = _tzfFixture();
        final source = Uint8List.fromList(gzip.encode(installed));

        final failedClient = _FunctionClient(
          (_) async => http.StreamedResponse(const Stream.empty(), 503),
        );
        final failedDownloader = ModelArtifactDownloader(client: failedClient);
        await expectLater(
          failedDownloader.download(_artifact(source, installed)),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.downloadFailed,
            ),
          ),
        );
        await failedDownloader.close();

        final truncatedClient = _FunctionClient(
          (_) async => _response([source.sublist(0, source.length - 1)]),
        );
        final truncatedDownloader = ModelArtifactDownloader(
          client: truncatedClient,
        );
        await expectLater(
          truncatedDownloader.download(_artifact(source, installed)),
          throwsA(isA<AsrException>()),
        );
        await truncatedDownloader.close();

        final mismatchClient = _FunctionClient(
          (_) async => _response([source]),
        );
        final mismatchDownloader = ModelArtifactDownloader(
          client: mismatchClient,
        );
        final mismatched = _artifact(
          source,
          installed,
        ).copyWith(sourceSha256: List.filled(64, '0').join());
        await expectLater(
          mismatchDownloader.download(mismatched),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelCorrupted,
            ),
          ),
        );
        await mismatchDownloader.close();
      },
    );

    test('rejects malformed gzip and extracted-format mismatch', () async {
      final malformed = Uint8List.fromList([1, 2, 3, 4]);
      final malformedClient = _FunctionClient(
        (_) async => _response([malformed]),
      );
      final malformedDownloader = ModelArtifactDownloader(
        client: malformedClient,
      );
      await expectLater(
        malformedDownloader.download(
          _artifact(malformed, _tzfFixture(), declaredSourceSize: 0),
        ),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.modelCorrupted,
          ),
        ),
      );
      await malformedDownloader.close();

      final wrongFormatBytes = Uint8List.fromList(gzip.encode([1, 2, 3, 4]));
      final wrongFormatClient = _FunctionClient(
        (_) async => _response([wrongFormatBytes]),
      );
      final wrongFormatDownloader = ModelArtifactDownloader(
        client: wrongFormatClient,
      );
      await expectLater(
        wrongFormatDownloader.download(
          _artifact(wrongFormatBytes, _tzfFixture(), declaredSourceSize: 0),
        ),
        throwsA(isA<AsrException>()),
      );
      await wrongFormatDownloader.close();
    });

    test('allows HTTPS redirects and rejects redirects to HTTP', () async {
      final installed = _tzfFixture();
      final source = Uint8List.fromList(gzip.encode(installed));
      final requests = <Uri>[];
      final redirectClient = _FunctionClient((request) async {
        requests.add(request.url);
        if (requests.length == 1) {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': '/pinned-model'},
          );
        }
        return _response([source]);
      });
      final redirectDownloader = ModelArtifactDownloader(
        client: redirectClient,
      );
      final redirected = await redirectDownloader.download(
        _artifact(source, installed),
      );
      expect(redirected.bytes, installed);
      expect(requests, [
        Uri.https('models.example.test', '/model'),
        Uri.https('models.example.test', '/pinned-model'),
      ]);
      await redirectDownloader.close();

      final insecureClient = _FunctionClient(
        (_) async => http.StreamedResponse(
          const Stream.empty(),
          302,
          headers: {'location': 'http://models.example.test/model'},
        ),
      );
      final insecureDownloader = ModelArtifactDownloader(
        client: insecureClient,
      );
      await expectLater(
        insecureDownloader.download(_artifact(source, installed)),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.invalidModelSource,
          ),
        ),
      );
      await insecureDownloader.close();

      final credentialedClient = _FunctionClient(
        (_) async => http.StreamedResponse(
          const Stream.empty(),
          302,
          headers: {
            'location': 'https://user:fixture@models.example.test/model',
          },
        ),
      );
      final credentialedDownloader = ModelArtifactDownloader(
        client: credentialedClient,
      );
      await expectLater(
        credentialedDownloader.download(_artifact(source, installed)),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.invalidModelSource,
          ),
        ),
      );
      await credentialedDownloader.close();
    });

    test(
      'coalesces identical downloads and isolates waiter cancellation',
      () async {
        final installed = _tzfFixture();
        final source = Uint8List.fromList(gzip.encode(installed));
        final requestStarted = Completer<void>();
        final chunks = StreamController<List<int>>();
        var requests = 0;
        final client = _FunctionClient((_) async {
          requests++;
          requestStarted.complete();
          return http.StreamedResponse(chunks.stream, 200);
        });
        final downloader = ModelArtifactDownloader(client: client);
        final firstCancellation = CancellationToken();
        final first = downloader.download(
          _artifact(source, installed),
          cancellation: firstCancellation,
        );
        await requestStarted.future;
        final second = downloader.download(_artifact(source, installed));
        await Future<void>.delayed(Duration.zero);
        firstCancellation.cancel();
        await expectLater(
          first,
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.cancelled,
            ),
          ),
        );
        chunks.add(source);
        await chunks.close();

        expect((await second).bytes, installed);
        expect(requests, 1);
        await downloader.close();
      },
    );

    test(
      'does not coalesce artifacts with conflicting installed identities',
      () async {
        final installed = _tzfFixture();
        final source = Uint8List.fromList(gzip.encode(installed));
        final allowResponses = Completer<void>();
        final secondRequestStarted = Completer<void>();
        var requests = 0;
        final client = _FunctionClient((_) async {
          requests++;
          if (requests == 2) secondRequestStarted.complete();
          await allowResponses.future;
          return _response([source]);
        });
        final downloader = ModelArtifactDownloader(client: client);
        final expected = _artifact(source, installed);
        final conflicting = expected.copyWith(
          installedSha256: List.filled(64, '0').join(),
        );
        final first = downloader.download(expected);
        final second = downloader.download(conflicting);
        await secondRequestStarted.future;
        allowResponses.complete();

        expect((await first).bytes, installed);
        await expectLater(
          second,
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelCorrupted,
            ),
          ),
        );
        expect(requests, 2);
        await downloader.close();
      },
    );
  });
}

AsrModelArtifact _artifact(
  Uint8List source,
  Uint8List installed, {
  int? declaredSourceSize,
}) => AsrModelArtifact(
  name: 'recognizer',
  sourceUri: Uri.https('models.example.test', '/model'),
  compression: ModelCompression.gzip,
  sourceSha256: sha256.convert(source).toString(),
  sourceSizeBytes: declaredSourceSize ?? source.length,
  installedSha256: sha256.convert(installed).toString(),
  installedSizeBytes: installed.length,
  format: 'TZF3',
);

Uint8List _tzfFixture() =>
    Uint8List.fromList([...'TZF3'.codeUnits, 0, 1, 2, 3, 4]);

http.StreamedResponse _response(List<List<int>> chunks) =>
    http.StreamedResponse(Stream.fromIterable(chunks), 200);

final class _FunctionClient extends http.BaseClient {
  _FunctionClient(this.handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
  handler;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (closed) throw StateError('Client is closed.');
    return handler(request);
  }

  @override
  void close() => closed = true;
}

extension on AsrModelArtifact {
  AsrModelArtifact copyWith({String? sourceSha256, String? installedSha256}) =>
      AsrModelArtifact(
        name: name,
        sourceUri: sourceUri,
        compression: compression,
        sourceSha256: sourceSha256 ?? this.sourceSha256,
        sourceSizeBytes: sourceSizeBytes,
        installedSha256: installedSha256 ?? this.installedSha256,
        installedSizeBytes: installedSizeBytes,
        format: format,
        version: version,
        license: license,
        licenseStatus: licenseStatus,
        licenseUri: licenseUri,
        additionalPermissionUri: additionalPermissionUri,
        noticeUri: noticeUri,
      );
}
