import 'dart:typed_data';

const int maxPickedAudioBytes = 100 * 1024 * 1024;

final class PickedAudioTooLargeException implements Exception {
  const PickedAudioTooLargeException();

  @override
  String toString() => 'This example accepts WAV files up to 100 MiB.';
}

Future<Uint8List> readPickedAudioBytes({
  required int expectedSize,
  required Future<Uint8List> Function() read,
}) async {
  if (expectedSize < 0 || expectedSize > maxPickedAudioBytes) {
    throw const PickedAudioTooLargeException();
  }
  final bytes = await read();
  if (bytes.length > maxPickedAudioBytes) {
    throw const PickedAudioTooLargeException();
  }
  return bytes;
}
