import 'package:cross_file/cross_file.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';

/// Downloads the explicitly selected catalog model and transcribes a native
/// file path supplied by the application's file picker.
Future<Transcript> transcribeSelectedWav(String selectedWavPath) async {
  final asr = FlutterASR();
  try {
    await asr.model.all();
    final recognizer = await asr.model.download('en-fa');
    return await asr.transcribe.fromFile(
      XFile.fileSystem(path: selectedWavPath),
      model: recognizer,
      language: 'en',
    );
  } finally {
    await asr.dispose();
  }
}

/// Transcribes bytes from an application-owned browser file picker.
Future<Transcript> transcribeSelectedBrowserWav(
  FlutterASR asr,
  AsrModel recognizer,
  XFile selectedAudio,
) async {
  final bytes = await selectedAudio.readAsBytes();
  return asr.transcribe.fromBytes(
    bytes,
    model: recognizer,
    language: 'en',
    format: AudioFormat.wav,
  );
}
