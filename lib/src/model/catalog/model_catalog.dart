import 'dart:convert';

import 'package:flutter/services.dart';

import '../../errors/asr_exception.dart';
import '../asr_model.dart';
import '../../transcribe/transcript.dart' show ModelCompression;

const String bundledModelCatalogAsset =
    'packages/flutter_tinyasr/assets/model_catalog/v1.json';

final class ModelCatalog {
  ModelCatalog._({
    required this.revision,
    required this.upstreamCommit,
    required this.apiVersion,
    required this.modelRepositoryCommit,
    required List<ModelCatalogEntry> models,
  }) : models = List.unmodifiable(models),
       _byId = Map.unmodifiable({for (final model in models) model.id: model});

  final String revision;
  final String upstreamCommit;
  final int apiVersion;
  final String modelRepositoryCommit;
  final List<ModelCatalogEntry> models;
  final Map<String, ModelCatalogEntry> _byId;

  ModelCatalogEntry? operator [](String id) => _byId[id];

  static ModelCatalog parse(String source) {
    try {
      final root = _object(jsonDecode(source), 'catalog');
      if (_integer(root['schemaVersion'], 'schemaVersion') != 1) {
        throw const FormatException('Unsupported catalog schema version.');
      }
      final revision = _string(root['catalogRevision'], 'catalogRevision');
      final upstream = _object(root['upstream'], 'upstream');
      final upstreamCommit = _string(upstream['commit'], 'upstream.commit');
      if (!_isGitSha(upstreamCommit)) {
        throw const FormatException('upstream.commit must be a full Git SHA.');
      }
      final apiVersion = _integer(
        upstream['cApiVersion'],
        'upstream.cApiVersion',
      );
      final repository = _object(root['modelRepository'], 'modelRepository');
      final modelRepositoryCommit = _string(
        repository['commit'],
        'modelRepository.commit',
      );
      if (!_isGitSha(modelRepositoryCommit)) {
        throw const FormatException(
          'modelRepository.commit must be a full Git SHA.',
        );
      }
      _digest(
        repository['checkpointsManifestSha256'],
        'modelRepository.checkpointsManifestSha256',
      );

      final artifactValues = _object(root['artifacts'], 'artifacts');
      final artifacts = <String, AsrModelArtifact>{};
      for (final entry in artifactValues.entries) {
        final value = _object(entry.value, 'artifacts.${entry.key}');
        final sourceUri = Uri.tryParse(
          _string(value['sourceUrl'], 'artifacts.${entry.key}.sourceUrl'),
        );
        if (sourceUri == null ||
            sourceUri.scheme != 'https' ||
            sourceUri.host.isEmpty ||
            sourceUri.userInfo.isNotEmpty ||
            sourceUri.hasQuery ||
            sourceUri.hasFragment) {
          throw FormatException(
            'artifacts.${entry.key}.sourceUrl must be an HTTPS URL.',
          );
        }
        final compressionName = _string(
          value['compression'],
          'artifacts.${entry.key}.compression',
        );
        final compression = switch (compressionName) {
          'none' => ModelCompression.none,
          'gzip' => ModelCompression.gzip,
          _ => throw FormatException(
            'Unsupported model compression: $compressionName.',
          ),
        };
        final artifact = AsrModelArtifact(
          name: entry.key,
          sourceUri: sourceUri,
          compression: compression,
          sourceSha256: _digest(
            value['sourceSha256'],
            'artifacts.${entry.key}.sourceSha256',
          ),
          sourceSizeBytes: _positiveInteger(
            value['sourceSizeBytes'],
            'artifacts.${entry.key}.sourceSizeBytes',
          ),
          installedSha256: _digest(
            value['installedSha256'],
            'artifacts.${entry.key}.installedSha256',
          ),
          installedSizeBytes: _positiveInteger(
            value['installedSizeBytes'],
            'artifacts.${entry.key}.installedSizeBytes',
          ),
          format: _string(value['format'], 'artifacts.${entry.key}.format'),
          version: value['version'] as String?,
          license: _optionalString(
            value['license'],
            'artifacts.${entry.key}.license',
          ),
          licenseStatus: _optionalString(
            value['licenseStatus'],
            'artifacts.${entry.key}.licenseStatus',
          ),
          licenseUri: _optionalHttpsUri(
            value['licenseUrl'],
            'artifacts.${entry.key}.licenseUrl',
          ),
          additionalPermissionUri: _optionalHttpsUri(
            value['additionalPermissionUrl'],
            'artifacts.${entry.key}.additionalPermissionUrl',
          ),
          noticeUri: _optionalHttpsUri(
            value['noticeUrl'],
            'artifacts.${entry.key}.noticeUrl',
          ),
        );
        if (artifacts.containsKey(entry.key)) {
          throw FormatException('Duplicate artifact id ${entry.key}.');
        }
        artifacts[entry.key] = artifact;
      }

      final modelValues = root['models'];
      if (modelValues is! List<Object?> || modelValues.isEmpty) {
        throw const FormatException('models must be a non-empty list.');
      }
      final models = <ModelCatalogEntry>[];
      final ids = <String>{};
      for (final rawModel in modelValues) {
        final value = _object(rawModel, 'models[]');
        final id = _string(value['id'], 'models[].id');
        if (id.trim() != id || id.isEmpty || !ids.add(id)) {
          throw FormatException('Invalid or duplicate model id: $id.');
        }
        final kind = ModelKind.values.firstWhere(
          (item) => item.name == value['kind'],
          orElse: () => throw FormatException('Unknown model kind for $id.'),
        );
        final rawLanguages = value['languages'];
        if (rawLanguages is! List<Object?>) {
          throw FormatException('models[$id].languages must be a list.');
        }
        final languages = rawLanguages
            .map((language) => _string(language, 'models[$id].languages[]'))
            .toList(growable: false);
        if (languages.toSet().length != languages.length ||
            languages.any((language) => !_validLanguageCode(language))) {
          throw FormatException('Invalid or duplicate language code for $id.');
        }
        final runtimeCompatibility = _string(
          value['runtimeCompatibility'],
          'models[$id].runtimeCompatibility',
        );
        final modelRevision = _string(
          value['revision'],
          'models[$id].revision',
        );
        final rawMetadata = _object(value['metadata'], 'models[$id].metadata');
        _digest(rawMetadata['sha256'], 'models[$id].metadata.sha256');
        _string(rawMetadata['path'], 'models[$id].metadata.path');
        final rawBindings = value['artifacts'];
        if (rawBindings is! List<Object?> || rawBindings.isEmpty) {
          throw FormatException(
            'models[$id].artifacts must be a non-empty list.',
          );
        }
        final bindings = <ModelCatalogArtifactBinding>[];
        final installNames = <String>{};
        for (final rawBinding in rawBindings) {
          final binding = _object(rawBinding, 'models[$id].artifacts[]');
          final artifactId = _string(
            binding['id'],
            'models[$id].artifacts[].id',
          );
          final artifact = artifacts[artifactId];
          if (artifact == null) {
            throw FormatException('Unknown artifact $artifactId for $id.');
          }
          final installName = _string(
            binding['installName'],
            'models[$id].artifacts[].installName',
          );
          if (!_validArtifactName(installName) ||
              !installNames.add(installName)) {
            throw FormatException('Invalid or duplicate install name for $id.');
          }
          bindings.add(
            ModelCatalogArtifactBinding(
              id: artifactId,
              installName: installName,
              artifact: artifact,
            ),
          );
        }
        models.add(
          ModelCatalogEntry(
            id: id,
            name: _string(value['name'], 'models[$id].name'),
            kind: kind,
            languages: languages,
            revision: modelRevision,
            runtimeCompatibility: runtimeCompatibility,
            metadataPath: rawMetadata['path']! as String,
            metadataSha256: rawMetadata['sha256']! as String,
            artifacts: bindings,
            license: _string(value['license'], 'models[$id].license'),
          ),
        );
      }
      return ModelCatalog._(
        revision: revision,
        upstreamCommit: upstreamCommit,
        apiVersion: apiVersion,
        modelRepositoryCommit: modelRepositoryCommit,
        models: models,
      );
    } on AsrException {
      rethrow;
    } on Object catch (error, stackTrace) {
      Error.throwWithStackTrace(
        AsrException(
          AsrExceptionCode.modelCorrupted,
          'The packaged model catalog is invalid.',
          cause: error.runtimeType.toString(),
        ),
        stackTrace,
      );
    }
  }
}

final class ModelCatalogEntry {
  ModelCatalogEntry({
    required this.id,
    required this.name,
    required this.kind,
    required List<String> languages,
    required this.revision,
    required this.runtimeCompatibility,
    required this.metadataPath,
    required this.metadataSha256,
    required List<ModelCatalogArtifactBinding> artifacts,
    required this.license,
  }) : languages = List.unmodifiable(languages),
       artifacts = List.unmodifiable(artifacts);

  final String id;
  final String name;
  final ModelKind kind;
  final List<String> languages;
  final String revision;
  final String runtimeCompatibility;
  final String metadataPath;
  final String metadataSha256;
  final List<ModelCatalogArtifactBinding> artifacts;
  final String license;

  int get downloadSizeBytes => artifacts.fold<int>(
    0,
    (total, binding) => total + binding.artifact.sourceSizeBytes,
  );

  int get installedSizeBytes => artifacts.fold<int>(
    0,
    (total, binding) => total + binding.artifact.installedSizeBytes,
  );

  AsrModel toAsrModel({required Object ownerToken, bool isInstalled = false}) {
    final primary = artifacts.firstWhere(
      (binding) => binding.installName == 'recognizer',
      orElse: () => artifacts.first,
    );
    return createAsrModel(
      ownerToken: ownerToken,
      id: id,
      name: name,
      kind: kind,
      sourceKind: ModelSourceKind.catalog,
      languages: languages,
      runtimeCompatibility: runtimeCompatibility,
      revision: revision,
      sha256: primary.artifact.installedSha256,
      downloadSizeBytes: downloadSizeBytes,
      installedSizeBytes: installedSizeBytes,
      artifacts: [
        for (final binding in artifacts)
          AsrModelArtifact(
            name: binding.installName,
            sourceUri: binding.artifact.sourceUri,
            compression: binding.artifact.compression,
            sourceSha256: binding.artifact.sourceSha256,
            sourceSizeBytes: binding.artifact.sourceSizeBytes,
            installedSha256: binding.artifact.installedSha256,
            installedSizeBytes: binding.artifact.installedSizeBytes,
            format: binding.artifact.format,
            version: binding.artifact.version,
            license: binding.artifact.license,
            licenseStatus: binding.artifact.licenseStatus,
            licenseUri: binding.artifact.licenseUri,
            additionalPermissionUri: binding.artifact.additionalPermissionUri,
            noticeUri: binding.artifact.noticeUri,
          ),
      ],
      isInstalled: isInstalled,
    );
  }
}

final class ModelCatalogArtifactBinding {
  const ModelCatalogArtifactBinding({
    required this.id,
    required this.installName,
    required this.artifact,
  });

  final String id;
  final String installName;
  final AsrModelArtifact artifact;
}

Future<ModelCatalog> loadBundledModelCatalog() async {
  try {
    return ModelCatalog.parse(
      await rootBundle.loadString(bundledModelCatalogAsset),
    );
  } on AsrException {
    rethrow;
  } on Object catch (error, stackTrace) {
    Error.throwWithStackTrace(
      AsrException(
        AsrExceptionCode.nativeError,
        'The offline model catalog could not be loaded.',
        cause: error.runtimeType.toString(),
      ),
      stackTrace,
    );
  }
}

Map<String, Object?> _object(Object? value, String name) {
  if (value is! Map<String, Object?>) {
    throw FormatException('$name must be a JSON object.');
  }
  return value;
}

String _string(Object? value, String name) {
  if (value is! String || value.trim().isEmpty) {
    throw FormatException('$name must be a non-empty string.');
  }
  return value;
}

String? _optionalString(Object? value, String name) {
  if (value == null) return null;
  if (value is! String || value.trim().isEmpty) {
    throw FormatException('$name must be a non-empty string when provided.');
  }
  return value;
}

Uri? _optionalHttpsUri(Object? value, String name) {
  if (value == null) return null;
  if (value is! String) {
    throw FormatException('$name must be an HTTPS URL when provided.');
  }
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw FormatException('$name must be an immutable HTTPS URL.');
  }
  return uri;
}

int _integer(Object? value, String name) {
  if (value is! int) throw FormatException('$name must be an integer.');
  return value;
}

int _positiveInteger(Object? value, String name) {
  final integer = _integer(value, name);
  if (integer <= 0) throw FormatException('$name must be positive.');
  return integer;
}

String _digest(Object? value, String name) {
  if (value is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(value)) {
    throw FormatException('$name must be a lowercase SHA-256 digest.');
  }
  return value;
}

bool _isGitSha(String value) => RegExp(r'^[0-9a-f]{40}$').hasMatch(value);

bool _validLanguageCode(String value) =>
    RegExp(r'^[a-z][a-z0-9_-]{0,31}$').hasMatch(value);

bool _validArtifactName(String value) =>
    RegExp(r'^[a-z0-9][a-z0-9._-]{0,63}$').hasMatch(value);
