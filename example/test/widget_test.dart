import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_tinyasr_example/main.dart';

void main() {
  testWidgets('offers the three recognition modes and model library', (
    tester,
  ) async {
    await tester.pumpWidget(const TinyAsrExampleApp());
    await tester.pump();

    expect(find.text('TinyASR'), findsOneWidget);
    expect(find.text('Transcribe a WAV file'), findsOneWidget);
    expect(find.text('Choose audio file'), findsOneWidget);
    expect(find.byTooltip('Diagnostics and test report'), findsOneWidget);
    expect(find.text('File'), findsWidgets);
    expect(find.text('Record'), findsWidgets);
    expect(find.text('Live'), findsWidgets);

    await tester.tap(find.text('Record').first);
    await tester.pump();
    expect(find.text('Record, then transcribe'), findsOneWidget);

    await tester.tap(find.text('Live').first);
    await tester.pump();
    expect(find.text('Live transcription'), findsOneWidget);
    expect(find.text('Start live'), findsOneWidget);

    await tester.tap(find.text('Models').last);
    await tester.pump();
    expect(find.text('Model library'), findsOneWidget);
    expect(find.text('Choose and manage models'), findsOneWidget);
    expect(find.byTooltip('Diagnostics and test report'), findsOneWidget);
  });
}
