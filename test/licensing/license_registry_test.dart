import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'FlutterASR registers bundled runtime and model license texts',
    () async {
      final asr = FlutterASR();
      await asr.dispose();

      final entries = await LicenseRegistry.licenses.toList();
      final packageNames = entries
          .map((entry) => entry.packages)
          .expand((packages) => packages)
          .toList();
      expect(packageNames, contains('TinyASR'));
      expect(packageNames, contains('TinyASR App Store additional permission'));
      expect(packageNames, contains('Silero VAD'));
      expect(packageNames, contains('Symphonia audio decoder'));
      expect(
        entries
            .firstWhere((entry) => entry.packages.contains('TinyASR'))
            .paragraphs
            .map((paragraph) => paragraph.text)
            .join('\n'),
        contains('GNU GENERAL PUBLIC LICENSE'),
      );
    },
  );
}
