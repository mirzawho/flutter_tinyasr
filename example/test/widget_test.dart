import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_tinyasr_example/main.dart';

Future<void> _scrollIntoListViewport(
  WidgetTester tester,
  Finder target, {
  required bool forward,
}) async {
  final list = find.byType(ListView).first;
  final viewport = tester.getRect(list);
  for (var attempt = 0; attempt < 20; attempt++) {
    if (target.evaluate().isNotEmpty) {
      final targetRect = tester.getRect(target);
      if (targetRect.top >= viewport.top &&
          targetRect.bottom <= viewport.bottom) {
        return;
      }
      final delta = targetRect.bottom > viewport.bottom ? -180.0 : 180.0;
      await tester.drag(list, Offset(0, delta));
    } else {
      await tester.drag(list, Offset(0, forward ? -180 : 180));
    }
    await tester.pumpAndSettle();
  }
  throw TestFailure('Could not scroll $target into the diagnostics viewport.');
}

void main() {
  testWidgets(
    'one navigation bar offers the three workflows and model library',
    (tester) async {
      await tester.pumpWidget(const TinyAsrExampleApp());
      await tester.pump();

      expect(find.text('TinyASR'), findsOneWidget);
      expect(find.text('Transcribe a WAV file'), findsOneWidget);
      expect(find.text('Choose audio file'), findsOneWidget);
      expect(find.byTooltip('Diagnostics and test report'), findsOneWidget);
      expect(find.byTooltip('Model library'), findsNothing);

      final navigation = find.byType(NavigationBar);
      expect(navigation, findsOneWidget);
      expect(find.byType(SegmentedButton), findsNothing);
      for (final label in const ['File', 'Record', 'Live', 'Models']) {
        expect(
          find.descendant(of: navigation, matching: find.text(label)),
          findsOneWidget,
        );
      }

      await tester.tap(
        find.descendant(of: navigation, matching: find.text('Record')),
      );
      await tester.pump();
      expect(find.text('Record, then transcribe'), findsOneWidget);

      await tester.tap(
        find.descendant(of: navigation, matching: find.text('Live')),
      );
      await tester.pump();
      expect(find.text('Live transcription'), findsOneWidget);
      expect(find.text('Start live'), findsOneWidget);

      await tester.tap(
        find.descendant(of: navigation, matching: find.text('Models')),
      );
      await tester.pump();
      expect(find.text('Model library'), findsOneWidget);
      expect(find.text('Choose and manage models'), findsOneWidget);
      expect(find.byTooltip('Diagnostics and test report'), findsOneWidget);
    },
  );

  testWidgets('transcript export stays unavailable before recognition', (
    tester,
  ) async {
    await tester.pumpWidget(const TinyAsrExampleApp());
    await tester.pump();
    final scrollView = find.byType(CustomScrollView).first;
    for (
      var attempt = 0;
      attempt < 12 && find.byType(PopupMenuButton<String>).evaluate().isEmpty;
      attempt++
    ) {
      await tester.drag(scrollView, const Offset(0, -220));
      await tester.pumpAndSettle();
    }

    final exportFinder = find.byType(PopupMenuButton<String>);
    expect(exportFinder, findsOneWidget);
    final exportMenu = tester.widget<PopupMenuButton<String>>(exportFinder);
    expect(exportMenu.enabled, isFalse);
    final entries = exportMenu
        .itemBuilder(tester.element(exportFinder))
        .whereType<PopupMenuItem<String>>()
        .map((item) => item.value)
        .toList();
    expect(
      entries,
      containsAll(const [
        'copy:json',
        'save:json',
        'copy:srt',
        'save:srt',
        'copy:vtt',
        'save:vtt',
      ]),
    );
  });

  testWidgets('Persian locale applies RTL to the example workflows', (
    tester,
  ) async {
    await tester.pumpWidget(const TinyAsrExampleApp(locale: Locale('fa')));
    await tester.pump();

    expect(
      Directionality.of(tester.element(find.text('TinyASR'))),
      TextDirection.rtl,
    );
    final navigation = find.byType(NavigationBar);
    expect(navigation, findsOneWidget);
    for (final label in const ['File', 'Record', 'Live', 'Models']) {
      expect(
        find.descendant(of: navigation, matching: find.text(label)),
        findsOneWidget,
      );
    }
  });

  testWidgets('wide layouts use a labeled navigation rail', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const TinyAsrExampleApp());
    await tester.pump();

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    final navigation = find.byType(NavigationRail);
    for (final label in const ['File', 'Record', 'Live', 'Models']) {
      expect(
        find.descendant(of: navigation, matching: find.text(label)),
        findsOneWidget,
      );
    }

    await tester.tap(
      find.descendant(of: navigation, matching: find.text('Models')),
    );
    await tester.pump();
    expect(find.text('Model library'), findsOneWidget);
  });

  testWidgets(
    'advanced recognition stays explicit and exposes installed-model guidance',
    (tester) async {
      await tester.pumpWidget(const TinyAsrExampleApp());
      await tester.pump();
      await tester.ensureVisible(find.text('Advanced recognition'));
      await tester.tap(find.text('Advanced recognition'));
      await tester.pumpAndSettle();

      expect(find.text('Detect language automatically'), findsOneWidget);
      expect(
        find.text('Install TinyLID in Models to enable automatic selection.'),
        findsOneWidget,
      );
      expect(find.text('Context words (optional)'), findsOneWidget);
      expect(find.text('Paragraph formatting'), findsOneWidget);
      expect(
        find.text('TinyPar stays off until you install it in Models.'),
        findsOneWidget,
      );
      final switches = tester.widgetList<SwitchListTile>(
        find.byType(SwitchListTile),
      );
      expect(switches.single.onChanged, isNull);
    },
  );

  testWidgets(
    'diagnostic monitoring and log capture are opt-in and stoppable',
    (tester) async {
      await tester.pumpWidget(const TinyAsrExampleApp());
      await tester.pump();
      await tester.tap(find.byTooltip('Diagnostics and test report').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Diagnostics and monitoring'), findsOneWidget);
      await _scrollIntoListViewport(
        tester,
        find.text('Start monitoring'),
        forward: true,
      );
      await tester.tap(find.text('Start monitoring'));
      await tester.pump();
      expect(find.text('Stop monitoring'), findsOneWidget);
      await tester.tap(find.text('Stop monitoring'));
      await tester.pump();
      expect(find.text('Start monitoring'), findsOneWidget);

      await _scrollIntoListViewport(
        tester,
        find.text('Start log capture'),
        forward: true,
      );
      expect(find.text('Start log capture'), findsOneWidget);
      await tester.tap(find.text('Start log capture'));
      await tester.pump();
      expect(find.text('Stop log capture'), findsOneWidget);
      await tester.tap(find.text('Stop log capture'));
      await tester.pump();
      expect(find.text('Start log capture'), findsOneWidget);

      await _scrollIntoListViewport(
        tester,
        find.text('Start monitoring'),
        forward: false,
      );
      await tester.tap(find.text('Start monitoring'));
      await tester.pump();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Diagnostics and monitoring'), findsNothing);
    },
  );
}
