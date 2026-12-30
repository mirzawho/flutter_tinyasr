import 'package:flutter/foundation.dart';

import '../transcribe/transcript.dart' show ModelCompression;

/// Kind of runtime artifact represented by a model handle.
enum ModelKind {
  /// A speech recognition model.
  recognizer,

  /// A TinyLID language-identification model.
  languageIdentification,

  /// An optional TinyPar paragraph-formatting model.
  paragraphFormatting,
}

/// How a model's bytes were supplied to the SDK.
enum ModelSourceKind {
  /// An entry from the SDK's pinned offline model catalog.
  catalog,

  /// Caller-selected external file or byte-backed input.
  selectedFile,

  /// An explicitly named application asset.
  asset,

  /// An explicitly requested HTTPS model source.
  customUrl,
}

/// An instance-owned handle to a validated TinyASR model registration.
///
/// Handles are returned by `FlutterASR.model`; they cannot be constructed by
/// callers or shared between `FlutterASR` instances. Installed bytes and a
/// loaded runtime are distinct states.
@immutable
final class AsrModel {
  AsrModel._({
    required this.id,
    required this.name,
    required this.kind,
    required this.sourceKind,
    required List<String> languages,
    this.runtimeCompatibility,
    this.revision,
    this.sha256,
    this.downloadSizeBytes,
    this.installedSizeBytes,
    List<AsrModelArtifact> artifacts = const [],
    this.isInstalled = false,
    this.isLoaded = false,
  }) : languages = List.unmodifiable(languages),
       artifacts = List.unmodifiable(artifacts);

  /// Stable SDK registration ID.
  final String id;

  /// Human-readable name from the model's source metadata.
  final String name;

  /// Runtime role of this model.
  final ModelKind kind;

  /// Source used to register or install the model.
  final ModelSourceKind sourceKind;

  /// Language codes validated or supplied by the model metadata.
  final List<String> languages;

  /// Runtime compatibility identity, when available.
  final String? runtimeCompatibility;

  /// Source revision recorded for this model, when available.
  final String? revision;

  /// SHA-256 identity of the installed primary artifact, when available.
  final String? sha256;

  /// Expected download size, or null when the source does not report it.
  final int? downloadSizeBytes;

  /// Verified installed size, or null when it is unavailable.
  final int? installedSizeBytes;

  /// Artifact provenance for this model and its explicit dependencies.
  final List<AsrModelArtifact> artifacts;

  /// Whether verified bytes are present in SDK-managed storage.
  final bool isInstalled;

  /// Whether the runtime model is currently loaded.
  final bool isLoaded;
}

/// A pinned artifact needed to install a catalog or explicitly downloaded model.
///
/// [sourceSha256] identifies the bytes returned by [sourceUri], before any
/// decompression. [installedSha256] and [installedSizeBytes] identify the
/// verified bytes stored by the SDK.
@immutable
final class AsrModelArtifact {
  /// Creates an artifact provenance record.
  const AsrModelArtifact({
    required this.name,
    required this.sourceUri,
    required this.compression,
    required this.sourceSha256,
    required this.sourceSizeBytes,
    required this.installedSha256,
    required this.installedSizeBytes,
    required this.format,
    this.version,
    this.license,
    this.licenseStatus,
    this.licenseUri,
    this.additionalPermissionUri,
    this.noticeUri,
  });

  /// The installation role, such as `recognizer`, `vad`, or `tinylid`.
  final String name;

  /// An immutable HTTPS artifact URL.
  final Uri sourceUri;

  /// Compression applied to the downloaded source bytes.
  final ModelCompression compression;

  /// SHA-256 of the exact source representation before decompression.
  final String sourceSha256;

  /// Expected byte length of the source representation.
  final int sourceSizeBytes;

  /// SHA-256 of the verified bytes installed for the runtime.
  final String installedSha256;

  /// Expected byte length after decompression and validation.
  final int installedSizeBytes;

  /// Declared artifact format, such as a TinyASR model or ONNX VAD.
  final String format;

  /// A format version declared by artifact metadata, if it has one.
  final String? version;

  /// The catalog's recorded license statement, or null when it is unknown.
  ///
  /// Custom BYOM artifacts stay null unless verified information is provided.
  final String? license;

  /// A concise provenance state for the catalog license evidence.
  ///
  /// This describes recorded evidence; it is not a legal clearance or a
  /// guarantee that the artifact's full history is known.
  final String? licenseStatus;

  /// An immutable HTTPS URL to the license text, when one is verified.
  final Uri? licenseUri;

  /// An immutable HTTPS URL to an additional permission, when applicable.
  final Uri? additionalPermissionUri;

  /// An immutable HTTPS URL to the source notice or model card.
  final Uri? noticeUri;

  /// Returns a JSON-compatible provenance map with URL query strings removed.
  Map<String, Object?> toJson() => {
    'name': name,
    'sourceUri': stripModelUriQuery(sourceUri).toString(),
    'compression': compression.name,
    'sourceSha256': sourceSha256,
    'sourceSizeBytes': sourceSizeBytes,
    'installedSha256': installedSha256,
    'installedSizeBytes': installedSizeBytes,
    'format': format,
    'version': version,
    'license': license,
    'licenseStatus': licenseStatus,
    'licenseUri': licenseUri?.toString(),
    'additionalPermissionUri': additionalPermissionUri?.toString(),
    'noticeUri': noticeUri?.toString(),
  };

  /// Parses and validates a persisted HTTPS artifact provenance map.
  ///
  /// Throws [FormatException] for invalid URLs, digests, sizes, or metadata.
  factory AsrModelArtifact.fromJson(Map<String, Object?> json) {
    final name = json['name'];
    final rawSourceUri = json['sourceUri'];
    final compressionName = json['compression'];
    final sourceSha256 = json['sourceSha256'];
    final sourceSizeBytes = json['sourceSizeBytes'];
    final installedSha256 = json['installedSha256'];
    final installedSizeBytes = json['installedSizeBytes'];
    final format = json['format'];
    final sourceUri = rawSourceUri is String
        ? Uri.tryParse(rawSourceUri)
        : null;
    final compression = ModelCompression.values
        .where((item) => item.name == compressionName)
        .firstOrNull;
    bool validDigest(Object? value) =>
        value is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(value);
    if (name is! String ||
        name.isEmpty ||
        sourceUri == null ||
        sourceUri.scheme != 'https' ||
        sourceUri.host.isEmpty ||
        sourceUri.userInfo.isNotEmpty ||
        sourceUri.hasQuery ||
        sourceUri.hasFragment ||
        compression == null ||
        !validDigest(sourceSha256) ||
        sourceSizeBytes is! int ||
        sourceSizeBytes <= 0 ||
        !validDigest(installedSha256) ||
        installedSizeBytes is! int ||
        installedSizeBytes <= 0 ||
        format is! String ||
        format.isEmpty) {
      throw const FormatException('Invalid model artifact provenance.');
    }
    String? optionalString(String key) {
      final value = json[key];
      if (value == null) return null;
      if (value is String) return value;
      throw const FormatException('Invalid optional artifact metadata.');
    }

    Uri? optionalUri(String key) {
      final value = optionalString(key);
      if (value == null) return null;
      final uri = Uri.tryParse(value);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment) {
        throw const FormatException('Invalid artifact reference URL.');
      }
      return uri;
    }

    return AsrModelArtifact(
      name: name,
      sourceUri: sourceUri,
      compression: compression,
      sourceSha256: sourceSha256 as String,
      sourceSizeBytes: sourceSizeBytes,
      installedSha256: installedSha256 as String,
      installedSizeBytes: installedSizeBytes,
      format: format,
      version: optionalString('version'),
      license: optionalString('license'),
      licenseStatus: optionalString('licenseStatus'),
      licenseUri: optionalUri('licenseUri'),
      additionalPermissionUri: optionalUri('additionalPermissionUri'),
      noticeUri: optionalUri('noticeUri'),
    );
  }
}

Uri stripModelUriQuery(Uri uri) {
  final value = uri.toString();
  final queryStart = value.indexOf('?');
  return queryStart < 0 ? uri : Uri.parse(value.substring(0, queryStart));
}

final Expando<Object> _modelOwners = Expando<Object>('flutter_tinyasr.owner');

AsrModel createAsrModel({
  required Object ownerToken,
  required String id,
  required String name,
  required ModelKind kind,
  required ModelSourceKind sourceKind,
  required List<String> languages,
  String? runtimeCompatibility,
  String? revision,
  String? sha256,
  int? downloadSizeBytes,
  int? installedSizeBytes,
  List<AsrModelArtifact> artifacts = const [],
  bool isInstalled = false,
  bool isLoaded = false,
}) {
  final model = AsrModel._(
    id: id,
    name: name,
    kind: kind,
    sourceKind: sourceKind,
    languages: languages,
    runtimeCompatibility: runtimeCompatibility,
    revision: revision,
    sha256: sha256,
    downloadSizeBytes: downloadSizeBytes,
    installedSizeBytes: installedSizeBytes,
    artifacts: artifacts,
    isInstalled: isInstalled,
    isLoaded: isLoaded,
  );
  _modelOwners[model] = ownerToken;
  return model;
}

bool isAsrModelOwnedBy(AsrModel model, Object ownerToken) =>
    identical(_modelOwners[model], ownerToken);
