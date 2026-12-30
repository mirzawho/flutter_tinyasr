import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/monitor/cpu_rate_calculator.dart';

void main() {
  group('CpuRateCalculator', () {
    test('keeps the first sample unavailable and permits values over 100%', () {
      final calculator = CpuRateCalculator();

      expect(
        calculator.addSample(
          cpuTime: const Duration(seconds: 4),
          monotonicTime: Duration.zero,
        ),
        isNull,
      );
      expect(
        calculator.addSample(
          cpuTime: const Duration(seconds: 5),
          monotonicTime: const Duration(milliseconds: 500),
        ),
        200,
      );
    });

    test('rejects reset CPU time and uses the next valid baseline', () {
      final calculator = CpuRateCalculator();
      calculator.addSample(
        cpuTime: const Duration(seconds: 10),
        monotonicTime: Duration.zero,
      );

      expect(
        calculator.addSample(
          cpuTime: const Duration(seconds: 9),
          monotonicTime: const Duration(seconds: 1),
        ),
        isNull,
      );
      expect(
        calculator.addSample(
          cpuTime: const Duration(seconds: 10),
          monotonicTime: const Duration(seconds: 2),
        ),
        100,
      );
    });

    test(
      'rejects nonpositive elapsed time and recovers from a new baseline',
      () {
        final calculator = CpuRateCalculator();
        calculator.addSample(
          cpuTime: const Duration(seconds: 1),
          monotonicTime: const Duration(seconds: 1),
        );

        expect(
          calculator.addSample(
            cpuTime: const Duration(seconds: 2),
            monotonicTime: const Duration(seconds: 1),
          ),
          isNull,
        );
        expect(
          calculator.addSample(
            cpuTime: const Duration(seconds: 3),
            monotonicTime: const Duration(seconds: 2),
          ),
          100,
        );
      },
    );

    test('an unavailable CPU sample clears the baseline', () {
      final calculator = CpuRateCalculator();
      calculator.addSample(
        cpuTime: const Duration(seconds: 1),
        monotonicTime: Duration.zero,
      );
      expect(
        calculator.addSample(
          cpuTime: null,
          monotonicTime: const Duration(seconds: 1),
        ),
        isNull,
      );
      expect(
        calculator.addSample(
          cpuTime: const Duration(seconds: 8),
          monotonicTime: const Duration(seconds: 2),
        ),
        isNull,
      );
      expect(
        calculator.addSample(
          cpuTime: const Duration(seconds: 9),
          monotonicTime: const Duration(seconds: 3),
        ),
        100,
      );
    });

    test('negative counters and clocks do not produce a CPU rate', () {
      final calculator = CpuRateCalculator();
      expect(
        calculator.addSample(
          cpuTime: const Duration(microseconds: -1),
          monotonicTime: Duration.zero,
        ),
        isNull,
      );
      expect(
        calculator.addSample(
          cpuTime: Duration.zero,
          monotonicTime: const Duration(microseconds: -1),
        ),
        isNull,
      );
      expect(
        calculator.addSample(
          cpuTime: const Duration(milliseconds: 10),
          monotonicTime: const Duration(milliseconds: 10),
        ),
        isNull,
      );
    });
  });
}
