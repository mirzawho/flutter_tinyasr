import '../errors/asr_exception.dart';

Stream<List<int>> openAudioPath(String path) => throw const AsrException(
  AsrExceptionCode.unsupportedPlatform,
  'Native file paths are not available on this platform; use an XFile.',
);
