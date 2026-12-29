import 'dart:typed_data';

/// SDK-owned temporary storage used while an artifact is being transferred.
/// Implementations must isolate files from caller-owned model sources.
abstract interface class ArtifactTemporaryStorage {
  Future<ArtifactTemporaryFile> createTemporaryArtifact();
}

/// One private temporary artifact. [write] is called in transfer order.
abstract interface class ArtifactTemporaryFile {
  Future<void> write(List<int> bytes);
  Future<Uint8List> readAll();
  Future<void> closeAndDelete();
}
