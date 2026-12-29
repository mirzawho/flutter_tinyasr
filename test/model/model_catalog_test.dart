import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/model/catalog/model_catalog.dart';
import 'package:flutter_tinyasr/src/model/asr_model.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Pinned model catalog', () {
    late String source;

    setUpAll(() async {
      source = await File('assets/model_catalog/v1.json').readAsString();
    });

    test(
      'bundled catalog exposes all pinned models without resolving online',
      () async {
        final catalog = await loadBundledModelCatalog();
        expect(
          catalog.upstreamCommit,
          '39021c5372df3d311c9968583c60331e03ab097b',
        );
        expect(catalog.apiVersion, 10);
        expect(
          catalog.modelRepositoryCommit,
          'fd84d0d9d53869464859e521b7e783ddae89f056',
        );
        expect(catalog.models.map((model) => model.id), [
          'en-fa',
          'fa',
          'fr-de',
          'tinylid',
          'tinypar',
        ]);
        expect(catalog['en-fa']!.languages, ['en', 'fa']);
        expect(catalog['fa']!.languages, ['fa']);
        expect(catalog['fr-de']!.languages, ['fr', 'de']);
        expect(catalog['tinylid']!.languages, contains('other'));
        expect(catalog['tinypar']!.languages, contains('unk'));
        expect(catalog['en-fa']!.artifacts.map((item) => item.installName), [
          'recognizer',
          'vad',
        ]);
        expect(
          catalog['en-fa']!.artifacts.last.artifact.sourceUri.scheme,
          'https',
        );
        final publicModel = catalog['en-fa']!.toAsrModel(ownerToken: Object());
        final publicRecognizer = publicModel.artifacts.first;
        final publicVad = publicModel.artifacts.last;
        expect(publicRecognizer.license, 'GPL-3.0-or-later');
        expect(publicRecognizer.licenseUri?.scheme, 'https');
        expect(publicRecognizer.additionalPermissionUri?.scheme, 'https');
        expect(publicRecognizer.noticeUri?.scheme, 'https');
        expect(
          publicVad.license,
          contains('exact upstream artifact revision is not recorded'),
        );
        expect(publicVad.licenseUri, isNull);
        expect(publicVad.licenseStatus, contains('unresolved'));
        expect(publicVad.noticeUri?.scheme, 'https');
      },
    );

    test('catalog descriptors retain compressed and installed identities', () {
      final catalog = ModelCatalog.parse(source);
      final recognizer = catalog['en-fa']!.artifacts.first.artifact;
      expect(recognizer.compression, ModelCompression.gzip);
      expect(recognizer.license, 'GPL-3.0-or-later');
      expect(recognizer.licenseStatus, contains('repository-declared'));
      expect(
        recognizer.additionalPermissionUri?.path,
        contains('LICENSE-EXCEPTION.md'),
      );
      expect(recognizer.sourceSizeBytes, 30111631);
      expect(
        recognizer.sourceSha256,
        '026ec5da9f9eede7619f2c18e1fe2766a389dd6368f998572d2edc7cb9e36411',
      );
      expect(recognizer.installedSizeBytes, 34619127);
      expect(
        recognizer.installedSha256,
        '35464d05b0f542c898a1194fb7d5abcb99f2743760abcf4dc48934e08a0583c8',
      );
      expect(catalog['tinypar']!.kind, ModelKind.paragraphFormatting);
      expect(catalog['tinylid']!.kind, ModelKind.languageIdentification);
    });

    test('rejects invalid source URLs and missing artifact integrity data', () {
      final invalidUrl = source.replaceFirst(
        'https://huggingface.co/TelegramMessenger/TinyASR/resolve/fd84d0d9d53869464859e521b7e783ddae89f056/models/en-fa.tzf.gz',
        'http://huggingface.co/TelegramMessenger/TinyASR/resolve/fd84d0d9d53869464859e521b7e783ddae89f056/models/en-fa.tzf.gz',
      );
      expect(
        () => ModelCatalog.parse(invalidUrl),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.modelCorrupted,
          ),
        ),
      );

      final signedUrl = source.replaceFirst(
        'https://huggingface.co/TelegramMessenger/TinyASR/resolve/fd84d0d9d53869464859e521b7e783ddae89f056/models/en-fa.tzf.gz',
        'https://huggingface.co/TelegramMessenger/TinyASR/resolve/fd84d0d9d53869464859e521b7e783ddae89f056/models/en-fa.tzf.gz?token=redacted',
      );
      expect(
        () => ModelCatalog.parse(signedUrl),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.modelCorrupted,
          ),
        ),
      );

      final decoded = jsonDecode(source) as Map<String, Object?>;
      final artifacts = decoded['artifacts']! as Map<String, Object?>;
      final firstArtifact =
          artifacts['recognizer_en_fa']! as Map<String, Object?>;
      firstArtifact['sourceSha256'] = 'not-a-digest';
      expect(
        () => ModelCatalog.parse(jsonEncode(decoded)),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.modelCorrupted,
          ),
        ),
      );

      final badLicenseUrl = jsonDecode(source) as Map<String, Object?>;
      final licenseArtifacts =
          badLicenseUrl['artifacts']! as Map<String, Object?>;
      final licensedArtifact =
          licenseArtifacts['recognizer_en_fa']! as Map<String, Object?>;
      licensedArtifact['licenseUrl'] = 'https://huggingface.co/TelegramMessenger/TinyASR/LICENSE?token=secret';
      expect(
        () => ModelCatalog.parse(jsonEncode(badLicenseUrl)),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.modelCorrupted,
          ),
        ),
      );
    });
  });
}
