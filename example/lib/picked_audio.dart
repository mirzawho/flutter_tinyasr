import 'dart:typed_data';

final class PickedAudio {
  const PickedAudio({
    required this.name,
    required this.bytes,
    required this.size,
  });

  final String name;
  final Uint8List bytes;
  final int size;
}
