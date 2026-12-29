import 'picked_audio.dart';
import 'audio_picker_stub.dart'
    if (dart.library.io) 'audio_picker_io.dart'
    if (dart.library.js_interop) 'audio_picker_web.dart'
    as platform;

export 'picked_audio.dart';

Future<PickedAudio?> pickWavAudio() => platform.pickWavAudio();
