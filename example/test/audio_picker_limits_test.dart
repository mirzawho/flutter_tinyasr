import 'dart:typed_data';

import 'package:flutter_tinyasr_example/audio_picker_limits.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('rejects oversized metadata before loading file bytes', () async {
    var readCalled = false;

    await expectLater(
      readPickedAudioBytes(
        expectedSize: maxPickedAudioBytes + 1,
        read: () async {
          readCalled = true;
          return Uint8List(0);
        },
      ),
      throwsA(isA<PickedAudioTooLargeException>()),
    );

    expect(readCalled, isFalse);
  });

  test('loads an in-range selected WAV payload', () async {
    final payload = Uint8List.fromList([1, 2, 3]);
    var readCount = 0;

    final bytes = await readPickedAudioBytes(
      expectedSize: payload.length,
      read: () async {
        readCount++;
        return payload;
      },
    );

    expect(bytes, same(payload));
    expect(readCount, 1);
  });
}
