import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const String fixtureUpstreamCommit = '39021c5372df3d311c9968583c60331e03ab097b';
const String fixtureModelCommit = 'fd84d0d9d53869464859e521b7e783ddae89f056';

final Uint8List fixtureEnglishRecognizer = Uint8List.fromList([
  ...'TZF3'.codeUnits,
  1,
  2,
  3,
]);
final Uint8List fixtureFrenchRecognizer = Uint8List.fromList([
  ...'TZF5'.codeUnits,
  4,
  5,
  6,
]);
final Uint8List fixtureVad = Uint8List.fromList([
  0x08,
  0x01,
  0x3a,
  0x02,
  0x08,
  0x00,
]);
final Uint8List fixtureTinyLid = Uint8List.fromList([
  ...'TLID'.codeUnits,
  1,
  0,
  0,
  0,
  1,
  2,
]);
final Uint8List fixtureTinyPar = Uint8List.fromList([
  ...'TPAR4'.codeUnits,
  0,
  0,
  0,
]);

Map<String, Uint8List> get fixtureArtifactBytes => {
  'en-fa': fixtureEnglishRecognizer,
  'fr-de': fixtureFrenchRecognizer,
  'vad': fixtureVad,
  'tinylid': fixtureTinyLid,
  'tinypar': fixtureTinyPar,
};

String fixtureModelCatalogJson({
  String modelIdPrefix = '',
  String revisionSuffix = 'r1',
  String englishLanguage = 'en',
  bool includeAuxiliary = false,
  bool includeParagraphFormatting = false,
}) {
  final artifactBytes = fixtureArtifactBytes;
  final artifacts = <String, Object?>{};
  for (final (id, path, key, format) in [
    ('recognizer_en', 'en.tzf', 'en-fa', 'TZF3'),
    ('recognizer_fr', 'fr.tzf', 'fr-de', 'TZF5'),
    ('vad', 'vad.onnx', 'vad', 'ONNX ModelProto'),
    ('tinylid', 'tinylid.bin', 'tinylid', 'TLID v1'),
    if (includeParagraphFormatting)
      ('tinypar', 'tinypar.tpar', 'tinypar', 'TPAR4'),
  ]) {
    final bytes = artifactBytes[key]!;
    final digest = sha256.convert(bytes).toString();
    artifacts[id] = {
      'sourceUrl': 'https://models.example.test/$path',
      'compression': 'none',
      'sourceSha256': digest,
      'sourceSizeBytes': bytes.length,
      'installedSha256': digest,
      'installedSizeBytes': bytes.length,
      'format': format,
      'version': null,
    };
  }
  final models = <Map<String, Object?>>[
    _fixtureModel(
      id: '${modelIdPrefix}en-fa',
      name: 'English fixture',
      language: englishLanguage,
      recognizerId: 'recognizer_en',
      revisionSuffix: revisionSuffix,
    ),
    _fixtureModel(
      id: '${modelIdPrefix}fr-de',
      name: 'French fixture',
      language: 'fr',
      recognizerId: 'recognizer_fr',
      revisionSuffix: revisionSuffix,
    ),
  ];
  if (includeAuxiliary) {
    models.add({
      'id': '${modelIdPrefix}tinylid',
      'name': 'TinyLID fixture',
      'kind': 'languageIdentification',
      'languages': ['en', 'fa'],
      'revision': 'fixture-${modelIdPrefix}tinylid-$revisionSuffix',
      'runtimeCompatibility': 'tinyasr-api-10@$fixtureUpstreamCommit',
      'metadata': {
        'path': 'models/tinylid.bin',
        'sha256': sha256.convert(fixtureTinyLid).toString(),
      },
      'artifacts': [
        {'id': 'tinylid', 'installName': 'tinylid'},
        {'id': 'vad', 'installName': 'vad'},
      ],
      'license': 'GPL-3.0-or-later fixture metadata',
    });
  }
  if (includeParagraphFormatting) {
    models.add({
      'id': '${modelIdPrefix}tinypar',
      'name': 'TinyPar fixture',
      'kind': 'paragraphFormatting',
      'languages': ['en', 'fa', 'fr', 'de', 'unk'],
      'revision': 'fixture-${modelIdPrefix}tinypar-$revisionSuffix',
      'runtimeCompatibility': 'tinyasr-api-10@$fixtureUpstreamCommit',
      'metadata': {
        'path': 'models/tinypar.tpar',
        'sha256': sha256.convert(fixtureTinyPar).toString(),
      },
      'artifacts': [
        {'id': 'tinypar', 'installName': 'tinypar'},
      ],
      'license': 'GPL-3.0-or-later fixture metadata',
    });
  }
  return jsonEncode({
    'schemaVersion': 1,
    'catalogRevision': 'fixture-$revisionSuffix',
    'upstream': {
      'repository': 'https://github.com/dkaraush/tinyasr',
      'commit': fixtureUpstreamCommit,
      'cApiVersion': 10,
      'lockFile': 'native/upstream/tinyasr.lock.json',
    },
    'modelRepository': {
      'url': 'https://huggingface.co/TelegramMessenger/TinyASR',
      'commit': fixtureModelCommit,
      'checkpointsManifestSha256': sha256.convert([1, 2, 3]).toString(),
    },
    'artifacts': artifacts,
    'models': models,
  });
}

Map<String, Object?> _fixtureModel({
  required String id,
  required String name,
  required String language,
  required String recognizerId,
  required String revisionSuffix,
}) => {
  'id': id,
  'name': name,
  'kind': 'recognizer',
  'languages': [language],
  'revision': 'fixture-$id-$revisionSuffix',
  'runtimeCompatibility': 'tinyasr-api-10@$fixtureUpstreamCommit',
  'metadata': {
    'path': 'checkpoints/$id/config.json',
    'sha256': sha256.convert([1, 2, 3]).toString(),
  },
  'artifacts': [
    {'id': recognizerId, 'installName': 'recognizer'},
    {'id': 'vad', 'installName': 'vad'},
  ],
  'license': 'GPL-3.0-or-later fixture metadata',
};
