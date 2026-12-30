import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

bool _registered = false;

/// Registers third-party license texts that Flutter cannot infer from the
/// package's root MIT license.
void registerFlutterTinyAsrLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(
      const ['TinyASR'],
      await rootBundle.loadString(
        'packages/flutter_tinyasr/LICENSES/GPL-3.0-or-later.txt',
      ),
    );
    yield LicenseEntryWithLineBreaks(
      const ['TinyASR App Store additional permission'],
      await rootBundle.loadString(
        'packages/flutter_tinyasr/LICENSES/TinyASR-App-Store-Exception.md',
      ),
    );
    yield LicenseEntryWithLineBreaks(
      const ['Silero VAD'],
      await rootBundle.loadString(
        'packages/flutter_tinyasr/LICENSES/SILERO-VAD-MIT.txt',
      ),
    );
    yield LicenseEntryWithLineBreaks(
      const ['Symphonia audio decoder'],
      await rootBundle.loadString(
        'packages/flutter_tinyasr/LICENSES/MPL-2.0.txt',
      ),
    );
  });
}
