import 'transcript.dart';

String joinTranscriptWords(Iterable<TranscriptWord> words) {
  final text = StringBuffer();
  var hasText = false;
  for (final word in words) {
    if (word.text.isEmpty) continue;
    if (hasText && !word.join) text.write(' ');
    text.write(word.text);
    hasText = true;
  }
  return text.toString();
}
