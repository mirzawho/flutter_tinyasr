import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';

import '../transcribe/transcript.dart';

sealed class AudioSource {
  const AudioSource();
}

final class FileAudioSource extends AudioSource {
  const FileAudioSource(this.file);

  final XFile file;
}

final class PathAudioSource extends AudioSource {
  const PathAudioSource(this.path);

  final String path;
}

final class EncodedAudioSource extends AudioSource {
  const EncodedAudioSource(this.bytes, this.format);

  final Uint8List bytes;
  final AudioFormat? format;
}

final class PcmAudioSource extends AudioSource {
  const PcmAudioSource({
    required this.bytes,
    required this.sampleRate,
    required this.channels,
    required this.encoding,
  });

  final Uint8List bytes;
  final int sampleRate;
  final int channels;
  final PcmEncoding encoding;
}

final class PcmStreamAudioSource extends AudioSource {
  const PcmStreamAudioSource({
    required this.chunks,
    required this.sampleRate,
    required this.channels,
    required this.encoding,
  });

  final Stream<Uint8List> chunks;
  final int sampleRate;
  final int channels;
  final PcmEncoding encoding;
}
