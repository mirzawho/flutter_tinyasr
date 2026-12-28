import 'dart:convert';
import 'dart:typed_data';

Uint8List waveChunk(String id, Uint8List data) {
  final result = Uint8List(8 + data.length + (data.length.isOdd ? 1 : 0));
  result.setRange(0, 4, ascii.encode(id));
  ByteData.sublistView(result).setUint32(4, data.length, Endian.little);
  result.setRange(8, 8 + data.length, data);
  return result;
}

Uint8List makeWave({
  required Uint8List pcm,
  int formatCode = 1,
  int sampleRate = 16000,
  int channels = 1,
  int bitsPerSample = 16,
  int? blockAlign,
  int? byteRate,
  int? dataLength,
  int? riffLength,
  bool includeFormat = true,
  List<Uint8List> chunksBeforeData = const [],
  List<Uint8List> chunksAfterData = const [],
}) {
  final fmt = Uint8List(16);
  ByteData.sublistView(fmt)
    ..setUint16(0, formatCode, Endian.little)
    ..setUint16(2, channels, Endian.little)
    ..setUint32(4, sampleRate, Endian.little)
    ..setUint32(
      8,
      byteRate ?? sampleRate * channels * (bitsPerSample ~/ 8),
      Endian.little,
    )
    ..setUint16(
      12,
      blockAlign ?? channels * (bitsPerSample ~/ 8),
      Endian.little,
    )
    ..setUint16(14, bitsPerSample, Endian.little);

  final body = BytesBuilder(copy: false)..add(ascii.encode('WAVE'));
  if (includeFormat) body.add(waveChunk('fmt ', fmt));
  for (final chunk in chunksBeforeData) {
    body.add(chunk);
  }
  final dataHeader = Uint8List(8)..setRange(0, 4, ascii.encode('data'));
  ByteData.sublistView(dataHeader)
      .setUint32(4, dataLength ?? pcm.length, Endian.little);
  body
    ..add(dataHeader)
    ..add(pcm);
  if (pcm.length.isOdd) body.addByte(0);
  for (final chunk in chunksAfterData) {
    body.add(chunk);
  }

  final contents = body.takeBytes();
  final result = Uint8List(8 + contents.length);
  result.setRange(0, 4, ascii.encode('RIFF'));
  ByteData.sublistView(result)
      .setUint32(4, riffLength ?? contents.length, Endian.little);
  result.setRange(8, result.length, contents);
  return result;
}

List<Uint8List> fragment(
  Uint8List bytes, [
  List<int> sizes = const [1, 3, 7, 2],
]) {
  final chunks = <Uint8List>[];
  var offset = 0;
  var sizeIndex = 0;
  while (offset < bytes.length) {
    final size = sizes[sizeIndex++ % sizes.length];
    final end = (offset + size < bytes.length) ? offset + size : bytes.length;
    chunks.add(Uint8List.sublistView(bytes, offset, end));
    offset = end;
  }
  return chunks;
}
