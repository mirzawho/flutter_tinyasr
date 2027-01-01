part of 'main.dart';

bool _isWave(Uint8List bytes) =>
    bytes.length >= 12 &&
    String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
    String.fromCharCodes(bytes.sublist(8, 12)) == 'WAVE';

Duration? _waveDuration(Uint8List bytes) {
  if (!_isWave(bytes)) return null;
  final data = ByteData.sublistView(bytes);
  var sampleRate = 0;
  var blockAlign = 0;
  var dataSize = 0;
  var offset = 12;
  while (offset + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
    final size = data.getUint32(offset + 4, Endian.little);
    final start = offset + 8;
    if (start + size > bytes.length) return null;
    if (id == 'fmt ' && size >= 16) {
      sampleRate = data.getUint32(start + 4, Endian.little);
      blockAlign = data.getUint16(start + 12, Endian.little);
    } else if (id == 'data') {
      dataSize = size;
      break;
    }
    offset = start + size + (size.isOdd ? 1 : 0);
  }
  if (sampleRate <= 0 || blockAlign <= 0 || dataSize <= 0) return null;
  return Duration(
    microseconds: (dataSize / (sampleRate * blockAlign) * 1e6).round(),
  );
}

bool _containsRtl(String text) => RegExp(r'[\u0590-\u08ff]').hasMatch(text);

String _kindLabel(ModelKind kind) => switch (kind) {
  ModelKind.recognizer => 'Speech recognizer',
  ModelKind.languageIdentification => 'Language identification',
  ModelKind.paragraphFormatting => 'Paragraph formatting',
};

String _phaseLabel(DownloadPhase? phase) => switch (phase) {
  DownloadPhase.downloading => 'Downloading',
  DownloadPhase.verifying => 'Verifying checksum',
  DownloadPhase.extracting => 'Extracting',
  DownloadPhase.installing => 'Installing',
  null => 'Starting download',
};

String _byteLabel(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KiB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GiB';
}

String _durationLabel(Duration duration) {
  final minutes = duration.inMinutes;
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  final tenths = (duration.inMilliseconds.remainder(1000) / 100).floor();
  return minutes == 0 ? '0:$seconds.$tenths' : '$minutes:$seconds';
}

String _friendlyError(Object error) {
  if (error is AsrException) return '${error.code.name}: ${error.message}';
  return '$error';
}

String _errorCode(Object error) =>
    error is AsrException ? error.code.name : error.runtimeType.toString();

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
