import 'dart:io';

import '../errors/asr_exception.dart';

Stream<List<int>> openAudioPath(String path) {
  if (path.isEmpty) {
    throw const AsrException(
      AsrExceptionCode.invalidAudio,
      'A native audio path must not be empty.',
    );
  }
  return File(path).openRead();
}
