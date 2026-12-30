import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';
import 'package:flutter_tinyasr/src/runtime/native/native_process_metrics_source.dart';

void main() {
  group('NativeProcessMetricsSource', () {
    test(
      'maps values and calculates only valid process CPU intervals',
      () async {
        var monotonicTime = Duration.zero;
        final cpuSamples = <Duration?>[
          const Duration(seconds: 5),
          const Duration(seconds: 6),
          const Duration(seconds: 3),
          const Duration(seconds: 4),
          null,
          const Duration(seconds: 8),
          const Duration(milliseconds: 8500),
        ];
        final source = NativeProcessMetricsSource(
          readCurrentRss: () => 4096,
          readPeakRss: () => 8192,
          readProcessCpuTime: () => cpuSamples.removeAt(0),
          readCpuCores: () => 8,
          readAvailableMemory: () async => 1024 * 1024,
          readProcessMemoryHeadroom: () async => 512 * 1024,
          monotonicTime: () => monotonicTime,
        );

        final first = await source.snapshot();
        expect(first.process.memoryBytes, 4096);
        expect(first.process.peakMemoryBytes, 8192);
        expect(first.process.cpuTime, const Duration(seconds: 5));
        expect(first.process.cpuPercent, isNull);
        expect(first.device.cpuCores, 8);
        expect(first.device.availableMemoryBytes, 1024 * 1024);
        expect(first.device.processMemoryHeadroomBytes, 512 * 1024);
        expect(first.device.thermalState, isNull);
        expect(first.device.isLowPowerMode, isNull);

        monotonicTime = const Duration(milliseconds: 500);
        final second = await source.snapshot();
        expect(second.process.cpuPercent, 200);

        monotonicTime = const Duration(seconds: 1);
        expect((await source.snapshot()).process.cpuPercent, isNull);

        monotonicTime = const Duration(seconds: 2);
        expect((await source.snapshot()).process.cpuPercent, 100);

        monotonicTime = const Duration(seconds: 3);
        expect((await source.snapshot()).process.cpuPercent, isNull);

        monotonicTime = const Duration(seconds: 4);
        expect((await source.snapshot()).process.cpuPercent, isNull);

        monotonicTime = const Duration(seconds: 5);
        expect((await source.snapshot()).process.cpuPercent, 50);
      },
    );

    test(
      'turns operating-system sampling failures into unavailable values',
      () async {
        final source = NativeProcessMetricsSource(
          readCurrentRss: () => throw UnsupportedError('rss'),
          readPeakRss: () => throw UnsupportedError('peak'),
          readProcessCpuTime: () => throw StateError('cpu'),
          readCpuCores: () => throw UnsupportedError('cores'),
          readAvailableMemory: () => Future<int?>.error(StateError('memory')),
          readProcessMemoryHeadroom: () =>
              Future<int?>.error(StateError('headroom')),
        );

        final snapshot = await source.snapshot();
        expect(snapshot.process.memoryBytes, isNull);
        expect(snapshot.process.peakMemoryBytes, isNull);
        expect(snapshot.process.cpuTime, isNull);
        expect(snapshot.process.cpuPercent, isNull);
        expect(snapshot.device.cpuCores, isNull);
        expect(snapshot.device.availableMemoryBytes, isNull);
        expect(snapshot.device.processMemoryHeadroomBytes, isNull);
      },
    );

    test('starts sampling on listen and stops after cancellation', () async {
      var rssReads = 0;
      final source = NativeProcessMetricsSource(
        readCurrentRss: () {
          rssReads++;
          return 4096;
        },
        readPeakRss: () => 8192,
        readProcessCpuTime: () => Duration.zero,
        readCpuCores: () => 8,
      );
      expect(rssReads, 0);

      final firstSample = Completer<void>();
      final subscription = source
          .stream(interval: const Duration(seconds: 1))
          .listen((_) {
            if (!firstSample.isCompleted) firstSample.complete();
          });
      await firstSample.future;
      await subscription.cancel();
      final readsAfterCancellation = rssReads;

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(rssReads, readsAfterCancellation);
    });

    test(
      'native process APIs feed the public opt-in monitoring snapshot',
      () async {
        final asr = FlutterASR();
        try {
          final first = await asr.monitor.snapshot();
          expect(first.process.memoryBytes, greaterThan(0));
          expect(first.process.peakMemoryBytes, greaterThan(0));
          expect(first.process.cpuTime, isNotNull);
          expect(first.process.cpuPercent, isNull);
          expect(first.device.cpuCores, greaterThan(0));
          if (Platform.isLinux || Platform.isAndroid || Platform.isWindows) {
            expect(first.device.availableMemoryBytes, greaterThan(0));
          } else {
            expect(first.device.availableMemoryBytes, isNull);
          }
          if (Platform.isIOS) {
            expect(
              first.device.processMemoryHeadroomBytes,
              anyOf(isNull, greaterThan(0)),
            );
          } else {
            expect(first.device.processMemoryHeadroomBytes, isNull);
          }

          await Future<void>.delayed(const Duration(milliseconds: 30));
          final second = await asr.monitor.snapshot();
          expect(second.process.cpuTime, isNotNull);
          expect(second.process.cpuPercent, isNotNull);
          expect(second.process.cpuPercent, greaterThanOrEqualTo(0));
        } finally {
          await asr.dispose();
        }
      },
    );
  });
}
