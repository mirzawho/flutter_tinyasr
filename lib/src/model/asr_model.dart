import 'package:flutter/foundation.dart';

enum ModelKind { recognizer, languageIdentification, paragraphFormatting }

enum ModelSourceKind { catalog, selectedFile, asset, customUrl }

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
    this.isInstalled = false,
    this.isLoaded = false,
  }) : languages = List.unmodifiable(languages);

  final String id;
  final String name;
  final ModelKind kind;
  final ModelSourceKind sourceKind;
  final List<String> languages;
  final String? runtimeCompatibility;
  final String? revision;
  final String? sha256;
  final int? downloadSizeBytes;
  final int? installedSizeBytes;
  final bool isInstalled;
  final bool isLoaded;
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
    isInstalled: isInstalled,
    isLoaded: isLoaded,
  );
  _modelOwners[model] = ownerToken;
  return model;
}

bool isAsrModelOwnedBy(AsrModel model, Object ownerToken) =>
    identical(_modelOwners[model], ownerToken);
