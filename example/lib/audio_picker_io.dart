import 'dart:io';

import 'package:flutter_file_dialog/flutter_file_dialog.dart';

import 'audio_picker_limits.dart';
import 'picked_audio.dart';

Future<PickedAudio?> pickWavAudio() async {
  final path = await FlutterFileDialog.pickFile(
    params: const OpenFileDialogParams(
      allowedUtiTypes: ['com.microsoft.waveform-audio'],
      fileExtensionsFilter: ['wav'],
      mimeTypesFilter: ['audio/wav', 'audio/x-wav'],
    ),
  );
  if (path == null) return null;
  final file = File(path);
  final size = await file.length();
  final bytes = await readPickedAudioBytes(
    expectedSize: size,
    read: file.readAsBytes,
  );
  return PickedAudio(
    name: path.split(Platform.pathSeparator).last,
    bytes: bytes,
    size: bytes.length,
  );
}
