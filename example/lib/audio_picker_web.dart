import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'audio_picker_limits.dart';
import 'picked_audio.dart';

Future<PickedAudio?> pickWavAudio() {
  final result = Completer<PickedAudio?>();
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = '.wav,audio/wav,audio/x-wav'
    ..style.display = 'none';
  final body = web.document.body;
  if (body == null) {
    throw StateError('The browser document is not ready.');
  }

  late JSFunction onChange;
  late JSFunction onFocus;
  var cleaned = false;
  void cleanup() {
    if (cleaned) return;
    cleaned = true;
    input.removeEventListener('change', onChange);
    web.window.removeEventListener('focus', onFocus);
    input.remove();
  }

  onChange = ((web.Event _) {
    unawaited(() async {
      try {
        final files = input.files;
        if (files == null || files.length == 0) {
          cleanup();
          if (!result.isCompleted) result.complete(null);
          return;
        }
        final file = files.item(0);
        if (file == null) {
          cleanup();
          if (!result.isCompleted) result.complete(null);
          return;
        }
        final size = file.size.toInt();
        final bytes = await readPickedAudioBytes(
          expectedSize: size,
          read: () async {
            final buffer = await file.arrayBuffer().toDart;
            return Uint8List.view(buffer.toDart);
          },
        );
        if (!result.isCompleted) {
          cleanup();
          result.complete(
            PickedAudio(name: file.name, bytes: bytes, size: bytes.length),
          );
        }
      } on Object catch (error, stackTrace) {
        cleanup();
        if (!result.isCompleted) result.completeError(error, stackTrace);
      }
    }());
  }).toJS;
  onFocus = ((web.Event _) {
    Timer(const Duration(milliseconds: 300), () {
      if (!result.isCompleted && (input.files?.length ?? 0) == 0) {
        cleanup();
        result.complete(null);
      }
    });
  }).toJS;

  input.addEventListener('change', onChange);
  web.window.addEventListener('focus', onFocus);
  body.append(input);
  input.click();
  return result.future;
}
