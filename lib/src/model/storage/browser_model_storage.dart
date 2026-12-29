import 'package:flutter/foundation.dart';

import '../../cancellation/cancellation_token.dart';
import '../../errors/asr_exception.dart';
import '../asr_model.dart';
import '../download/artifact_temporary_storage.dart';
import 'browser_model_storage_stub.dart'
    if (dart.library.js_interop) 'browser_model_storage_web.dart'
    as platform;

enum BrowserStorageAdapter { opfs, indexedDb }

enum BrowserStoragePreference { automatic, indexedDbForTesting }

enum BrowserStorageWriteBoundary {
  afterStagingRecord,
  afterArtifactWrite,
  beforeManifestCommit,
}

typedef BrowserStorageFaultInjector = Future<void> Function(
  BrowserStorageWriteBoundary boundary,
  int artifactIndex,
);

@immutable
final class BrowserStorageInfo {
  const BrowserStorageInfo({
    required this.adapter,
    required this.persistenceGranted,
    this.originUsageBytes,
    this.originQuotaBytes,
  });

  final BrowserStorageAdapter adapter;

  /// Whether the browser currently reports persistent origin storage, or null
  /// when that status could not be queried. This does not imply protection
  /// from explicit user deletion.
  final bool? persistenceGranted;

  /// Browser-provided origin-wide estimates, not device memory or free disk.
  final int? originUsageBytes;
  final int? originQuotaBytes;
}

@immutable
final class BrowserModelArtifactInput {
  BrowserModelArtifactInput({
    required this.name,
    required this.sha256,
    required Uint8List bytes,
    this.descriptor,
  }) : _bytes = Uint8List.fromList(bytes);

  final String name;
  final String sha256;
  final Uint8List _bytes;
  final AsrModelArtifact? descriptor;

  Uint8List get bytes => Uint8List.fromList(_bytes);
}

@immutable
final class BrowserModelInstallation {
  BrowserModelInstallation({
    required this.id,
    required this.sourceKind,
    required this.kind,
    required List<String> languages,
    required this.revision,
    required List<BrowserModelArtifactInput> artifacts,
    this.runtimeCompatibility,
  }) : languages = List.unmodifiable(languages),
       artifacts = List.unmodifiable(artifacts) {
    if (sourceKind != ModelSourceKind.catalog &&
        sourceKind != ModelSourceKind.customUrl) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'Browser managed installs must be catalog or custom URL models.',
      );
    }
    if (id.trim().isEmpty || id.length > 256 || revision.trim().isEmpty) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'A browser model install needs a stable id and revision.',
      );
    }
    if (artifacts.isEmpty ||
        artifacts.map((item) => item.name).toSet().length != artifacts.length) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'A browser model install must contain uniquely named artifacts.',
      );
    }
  }

  final String id;
  final ModelSourceKind sourceKind;
  final ModelKind kind;
  final List<String> languages;
  final String revision;
  final String? runtimeCompatibility;
  final List<BrowserModelArtifactInput> artifacts;
}

@immutable
final class BrowserModelArtifactReference {
  const BrowserModelArtifactReference({
    required this.name,
    required this.sha256,
    required this.sizeBytes,
    this.descriptor,
  });

  final String name;
  final String sha256;
  final int sizeBytes;
  final AsrModelArtifact? descriptor;

  Map<String, Object> toJson() => {
    'name': name,
    'sha256': sha256,
    'sizeBytes': sizeBytes,
    if (descriptor != null) 'descriptor': descriptor!.toJson(),
  };

  factory BrowserModelArtifactReference.fromJson(Map<String, Object?> json) {
    final rawDescriptor = json['descriptor'];
    final descriptor = rawDescriptor == null
        ? null
        : AsrModelArtifact.fromJson(
            (rawDescriptor as Map).cast<String, Object?>(),
          );
    final reference = BrowserModelArtifactReference(
      name: json['name']! as String,
      sha256: json['sha256']! as String,
      sizeBytes: json['sizeBytes']! as int,
      descriptor: descriptor,
    );
    if (descriptor != null &&
        (descriptor.name != reference.name ||
            descriptor.installedSha256 != reference.sha256 ||
            descriptor.installedSizeBytes != reference.sizeBytes)) {
      throw const FormatException('Artifact provenance does not match bytes.');
    }
    return reference;
  }
}

@immutable
final class BrowserModelManifest {
  BrowserModelManifest({
    required this.schemaVersion,
    required this.id,
    required this.sourceKind,
    required this.storageAdapter,
    required this.kind,
    required List<String> languages,
    required this.revision,
    required List<BrowserModelArtifactReference> artifacts,
    required this.committedAt,
    this.runtimeCompatibility,
  }) : languages = List.unmodifiable(languages),
       artifacts = List.unmodifiable(artifacts);

  static const currentSchemaVersion = 1;

  final int schemaVersion;
  final String id;
  final ModelSourceKind sourceKind;
  final BrowserStorageAdapter storageAdapter;
  final ModelKind kind;
  final List<String> languages;
  final String revision;
  final String? runtimeCompatibility;
  final List<BrowserModelArtifactReference> artifacts;
  final DateTime committedAt;

  Map<String, Object?> toJson() => {
    'schemaVersion': schemaVersion,
    'id': id,
    'sourceKind': sourceKind.name,
    'storageAdapter': storageAdapter.name,
    'kind': kind.name,
    'languages': languages,
    'revision': revision,
    'runtimeCompatibility': runtimeCompatibility,
    'artifacts': artifacts.map((artifact) => artifact.toJson()).toList(),
    'committedAt': committedAt.toUtc().toIso8601String(),
  };

  factory BrowserModelManifest.fromJson(Map<String, Object?> json) {
    ModelSourceKind? sourceKind;
    BrowserStorageAdapter? storageAdapter;
    for (final kind in ModelSourceKind.values) {
      if (kind.name == json['sourceKind']) sourceKind = kind;
    }
    for (final adapter in BrowserStorageAdapter.values) {
      if (adapter.name == json['storageAdapter']) storageAdapter = adapter;
    }
    if (json['schemaVersion'] != currentSchemaVersion ||
        sourceKind == null ||
        storageAdapter == null ||
        (sourceKind != ModelSourceKind.catalog &&
            sourceKind != ModelSourceKind.customUrl)) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'Browser model manifest schema or source kind is unsupported.',
      );
    }
    final rawArtifacts = json['artifacts'];
    final rawKind = json['kind'];
    final rawLanguages = json['languages'] ?? const <Object?>[];
    final rawCommittedAt = json['committedAt'];
    final kind = ModelKind.values
        .where((item) => item.name == rawKind)
        .firstOrNull;
    if (rawArtifacts is! List ||
        rawCommittedAt is! String ||
        (rawKind != null && kind == null) ||
        rawLanguages is! List ||
        rawLanguages.any((language) => language is! String)) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'Browser model manifest is incomplete.',
      );
    }
    try {
      return BrowserModelManifest(
        schemaVersion: currentSchemaVersion,
        id: json['id']! as String,
        sourceKind: sourceKind,
        storageAdapter: storageAdapter,
        kind: kind ?? ModelKind.recognizer,
        languages: rawLanguages.cast<String>(),
        revision: json['revision']! as String,
        runtimeCompatibility: json['runtimeCompatibility'] as String?,
        artifacts: List.unmodifiable(
          rawArtifacts.map(
            (artifact) => BrowserModelArtifactReference.fromJson(
              (artifact as Map).cast<String, Object?>(),
            ),
          ),
        ),
        committedAt: DateTime.parse(rawCommittedAt).toUtc(),
      );
    } on Object {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'Browser model manifest could not be decoded.',
      );
    }
  }
}

abstract interface class BrowserModelStorage
    implements ArtifactTemporaryStorage {
  static Future<BrowserModelStorage> open({
    BrowserStoragePreference preference = BrowserStoragePreference.automatic,
    @visibleForTesting BrowserStorageFaultInjector? faultInjector,
  }) => platform.openBrowserModelStorage(
    preference: preference,
    faultInjector: faultInjector,
  );

  BrowserStorageInfo get info;

  Future<BrowserModelManifest?> manifest(String id);
  Future<List<BrowserModelManifest>> installed();
  Future<bool> isInstalled(String id);
  Future<BrowserModelManifest> install(
    BrowserModelInstallation installation, {
    CancellationToken? cancellation,
  });
  Future<Uint8List> readArtifact(String id, String name);
  Future<void> remove(String id);
  Future<void> recover();
  @visibleForTesting
  Future<void> evictArtifactForTesting(String sha256);
  Future<void> close();
}
