import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';

import '../../model/asr_model.dart';
import '../../monitor/asr_snapshot.dart';
import '../../monitor/cpu_rate_calculator.dart';
import '../runtime_backend.dart';

/// Reads opt-in process-wide measurements from the current native process.
///
/// This source performs no work until a snapshot is requested. RSS and the
/// high-watermark come from Dart's process API; process CPU time uses
/// `clock_gettime(CLOCK_PROCESS_CPUTIME_ID)` on POSIX and `GetProcessTimes` on
/// Windows. Values that an API cannot provide are left unavailable.
final class NativeProcessMetricsSource implements MetricsSource {
  NativeProcessMetricsSource({
    int? Function()? readCurrentRss,
    int? Function()? readPeakRss,
    Duration? Function()? readProcessCpuTime,
    int? Function()? readCpuCores,
    Future<int?> Function()? readAvailableMemory,
    Future<int?> Function()? readProcessMemoryHeadroom,
    Duration Function()? monotonicTime,
  }) : _readCurrentRss = readCurrentRss ?? _currentRss,
       _readPeakRss = readPeakRss ?? _peakRss,
       _providedCpuTimeReader = readProcessCpuTime,
       _readCpuCores = readCpuCores ?? _logicalProcessorCount,
       _providedAvailableMemoryReader = readAvailableMemory,
       _providedMemoryHeadroomReader = readProcessMemoryHeadroom,
       _providedMonotonicTime = monotonicTime,
       _stopwatch = Stopwatch()..start();

  final int? Function() _readCurrentRss;
  final int? Function() _readPeakRss;
  final Duration? Function()? _providedCpuTimeReader;
  final int? Function() _readCpuCores;
  final Future<int?> Function()? _providedAvailableMemoryReader;
  final Future<int?> Function()? _providedMemoryHeadroomReader;
  final Duration Function()? _providedMonotonicTime;
  final Stopwatch _stopwatch;
  final CpuRateCalculator _cpuRate = CpuRateCalculator();
  Duration? Function()? _nativeCpuTimeReader;
  int? Function()? _nativeWindowsMemoryReader;
  int? Function()? _nativeIosHeadroomReader;

  @override
  Future<AsrSnapshot> snapshot({AsrModel? model}) =>
      _snapshot(model: model, rateCalculator: _cpuRate);

  Future<AsrSnapshot> _snapshot({
    required AsrModel? model,
    required CpuRateCalculator rateCalculator,
  }) async {
    final cpuTime = _safeRead(_readProcessCpuTime);
    final cpuPercent = rateCalculator.addSample(
      cpuTime: cpuTime,
      monotonicTime: _monotonicTime(),
    );

    return AsrSnapshot(
      timestamp: DateTime.now().toUtc(),
      sampleInterval: Duration.zero,
      process: ProcessMetrics(
        memoryBytes: _safePositive(_readCurrentRss),
        peakMemoryBytes: _safePositive(_readPeakRss),
        cpuTime: cpuTime,
        cpuPercent: cpuPercent,
      ),
      device: DeviceMetrics(
        cpuCores: _safePositive(_readCpuCores),
        availableMemoryBytes: await _safeReadAsync(_readDeviceAvailableMemory),
        processMemoryHeadroomBytes: await _safeReadAsync(
          _readProcessMemoryHeadroom,
        ),
      ),
      models: const [],
      activeTranscriptions: const [],
    );
  }

  @override
  Stream<AsrSnapshot> stream({
    Duration interval = const Duration(seconds: 1),
    AsrModel? model,
  }) {
    if (interval <= Duration.zero) {
      throw ArgumentError.value(interval, 'interval', 'must be positive');
    }

    return Stream<AsrSnapshot>.multi((controller) {
      var cancelled = false;
      var paused = false;
      final rateCalculator = CpuRateCalculator();
      Timer? timer;
      Future<void>? pending;
      Duration? previousSampleTime;

      Future<void> sample() async {
        if (cancelled || paused || pending != null) return;
        final now = _monotonicTime();
        final sampleInterval = previousSampleTime == null
            ? Duration.zero
            : now - previousSampleTime!;
        previousSampleTime = now;
        final current = _snapshot(model: model, rateCalculator: rateCalculator);
        pending = current.then((snapshot) {
          if (!cancelled && !paused) {
            controller.add(
              AsrSnapshot(
                timestamp: snapshot.timestamp,
                sampleInterval: sampleInterval,
                process: snapshot.process,
                device: snapshot.device,
                models: snapshot.models,
                activeTranscriptions: snapshot.activeTranscriptions,
                wasmLinearMemoryBytes: snapshot.wasmLinearMemoryBytes,
                modelsTruncated: snapshot.modelsTruncated,
                activeOperationCount: snapshot.activeOperationCount,
                operationsTruncated: snapshot.operationsTruncated,
              ),
            );
          }
        });
        try {
          await pending;
        } on Object catch (error, stackTrace) {
          if (!cancelled && !paused) controller.addError(error, stackTrace);
        } finally {
          pending = null;
        }
      }

      void startTimer() {
        if (cancelled || paused || timer != null) return;
        timer = Timer.periodic(interval, (_) => unawaited(sample()));
      }

      startTimer();
      unawaited(sample());
      controller
        ..onPause = () {
          paused = true;
          timer?.cancel();
          timer = null;
        }
        ..onResume = () {
          paused = false;
          startTimer();
        }
        ..onCancel = () async {
          cancelled = true;
          timer?.cancel();
          timer = null;
          await pending;
        };
    }, isBroadcast: false);
  }

  Duration? _readProcessCpuTime() {
    final provided = _providedCpuTimeReader;
    if (provided != null) return provided();
    return (_nativeCpuTimeReader ??= _createNativeCpuTimeReader())();
  }

  Duration _monotonicTime() =>
      _providedMonotonicTime?.call() ?? _stopwatch.elapsed;

  Future<int?> _readDeviceAvailableMemory() {
    final provided = _providedAvailableMemoryReader;
    if (provided != null) return provided();
    if (Platform.isLinux || Platform.isAndroid) {
      return _readLinuxMemAvailable();
    }
    if (Platform.isWindows) {
      final reader = _nativeWindowsMemoryReader ??=
          _createWindowsAvailableMemoryReader();
      return Future<int?>.value(reader?.call());
    }
    return Future<int?>.value(null);
  }

  Future<int?> _readProcessMemoryHeadroom() {
    final provided = _providedMemoryHeadroomReader;
    if (provided != null) return provided();
    if (!Platform.isIOS) return Future<int?>.value(null);
    final reader = _nativeIosHeadroomReader ??= _createIosHeadroomReader();
    return Future<int?>.value(reader?.call());
  }

  static int? _currentRss() => ProcessInfo.currentRss;

  static int? _peakRss() => ProcessInfo.maxRss;

  static int? _logicalProcessorCount() => Platform.numberOfProcessors;

  static Future<int?> _readLinuxMemAvailable() async {
    try {
      for (final line in await File('/proc/meminfo').readAsLines()) {
        final match = RegExp(r'^MemAvailable:\s+([0-9]+)\s+kB\s*$')
            .firstMatch(line);
        if (match == null) continue;
        final kilobytes = int.tryParse(match.group(1)!);
        return kilobytes == null ? null : kilobytes * 1024;
      }
    } on Object {
      return null;
    }
    return null;
  }

  static int? _safePositive(int? Function() read) {
    final value = _safeRead(read);
    return value != null && value > 0 ? value : null;
  }

  static T? _safeRead<T>(T? Function() read) {
    try {
      return read();
    } on Object {
      return null;
    }
  }

  static Future<T?> _safeReadAsync<T>(Future<T?> Function() read) async {
    try {
      final value = await read();
      return value is num && value < 0 ? null : value;
    } on Object {
      return null;
    }
  }

  static int? Function()? _createWindowsAvailableMemoryReader() {
    try {
      return _WindowsMemoryReader(ffi.DynamicLibrary.open('kernel32.dll')).read;
    } on Object {
      return null;
    }
  }

  static int? Function()? _createIosHeadroomReader() {
    try {
      final availableMemory = ffi.DynamicLibrary.process()
          .lookupFunction<
            _ProcessAvailableMemoryNative,
            _ProcessAvailableMemoryDart
          >('os_proc_available_memory');
      return () {
        try {
          final bytes = availableMemory();
          // Apple documents zero both when no app memory limit applies (for
          // example, a Simulator process) and after that limit is exceeded.
          // Neither case is a useful headroom measurement.
          return bytes > 0 ? bytes : null;
        } on Object {
          return null;
        }
      };
    } on Object {
      return null;
    }
  }

  static Duration? Function() _createNativeCpuTimeReader() {
    if (Platform.isWindows) {
      try {
        return _WindowsCpuTimeReader(ffi.DynamicLibrary.open('kernel32.dll'))
            .read;
      } on Object {
        return () => null;
      }
    }

    final abi = ffi.Abi.current();
    if (abi == ffi.Abi.androidArm ||
        abi == ffi.Abi.iosArm ||
        abi == ffi.Abi.linuxArm) {
      // The fixed-width timespec layout below is for 64-bit POSIX ABIs.
      // Leave CPU time unavailable on legacy 32-bit ABIs rather than decode
      // an OS structure using the wrong field widths.
      return () => null;
    }

    try {
      final clockGettime = ffi.DynamicLibrary.process()
          .lookupFunction<_ClockGettimeNative, _ClockGettimeDart>(
            'clock_gettime',
          );
      final clockId = Platform.isMacOS || Platform.isIOS ? 12 : 2;
      return () {
        final value = calloc<_Timespec>();
        try {
          if (clockGettime(clockId, value) != 0) return null;
          final seconds = value.ref.seconds;
          final nanoseconds = value.ref.nanoseconds;
          if (seconds < 0 || nanoseconds < 0 || nanoseconds >= 1000000000) {
            return null;
          }
          return Duration(seconds: seconds, microseconds: nanoseconds ~/ 1000);
        } on Object {
          return null;
        } finally {
          calloc.free(value);
        }
      };
    } on Object {
      return () => null;
    }
  }
}

typedef _ClockGettimeNative = ffi.Int32 Function(
  ffi.Int32 clockId,
  ffi.Pointer<_Timespec> value,
);
typedef _ClockGettimeDart = int Function(
  int clockId,
  ffi.Pointer<_Timespec> value,
);

final class _Timespec extends ffi.Struct {
  @ffi.Int64()
  external int seconds;

  @ffi.Int64()
  external int nanoseconds;
}

final class _WindowsCpuTimeReader {
  _WindowsCpuTimeReader(ffi.DynamicLibrary library)
    : _getCurrentProcess = library
          .lookupFunction<_GetCurrentProcessNative, _GetCurrentProcessDart>(
            'GetCurrentProcess',
          ),
      _getProcessTimes = library
          .lookupFunction<_GetProcessTimesNative, _GetProcessTimesDart>(
            'GetProcessTimes',
          );

  final _GetCurrentProcessDart _getCurrentProcess;
  final _GetProcessTimesDart _getProcessTimes;

  Duration? read() {
    final creationTime = calloc<_FileTime>();
    final exitTime = calloc<_FileTime>();
    final kernelTime = calloc<_FileTime>();
    final userTime = calloc<_FileTime>();
    try {
      if (_getProcessTimes(
            _getCurrentProcess(),
            creationTime,
            exitTime,
            kernelTime,
            userTime,
          ) ==
          0) {
        return null;
      }
      final ticks =
          _fileTimeTicks(kernelTime.ref) + _fileTimeTicks(userTime.ref);
      return ticks >= 0 ? Duration(microseconds: ticks ~/ 10) : null;
    } on Object {
      return null;
    } finally {
      calloc
        ..free(creationTime)
        ..free(exitTime)
        ..free(kernelTime)
        ..free(userTime);
    }
  }

  static int _fileTimeTicks(_FileTime value) => (value.high << 32) + value.low;
}

/// Reads system-wide available physical memory through the documented Win32
/// memory status API. The result is device memory, not process headroom.
final class _WindowsMemoryReader {
  _WindowsMemoryReader(ffi.DynamicLibrary library)
    : _globalMemoryStatus = library
          .lookupFunction<_GlobalMemoryStatusNative, _GlobalMemoryStatusDart>(
            'GlobalMemoryStatusEx',
          );

  final _GlobalMemoryStatusDart _globalMemoryStatus;

  int? read() {
    final status = calloc<_MemoryStatusEx>();
    try {
      status.ref.length = ffi.sizeOf<_MemoryStatusEx>();
      if (_globalMemoryStatus(status) == 0) return null;
      return status.ref.availablePhysical;
    } on Object {
      return null;
    } finally {
      calloc.free(status);
    }
  }
}

typedef _GetCurrentProcessNative = ffi.Pointer<ffi.Void> Function();
typedef _GetCurrentProcessDart = ffi.Pointer<ffi.Void> Function();
typedef _GetProcessTimesNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void> process,
  ffi.Pointer<_FileTime> creationTime,
  ffi.Pointer<_FileTime> exitTime,
  ffi.Pointer<_FileTime> kernelTime,
  ffi.Pointer<_FileTime> userTime,
);
typedef _GetProcessTimesDart = int Function(
  ffi.Pointer<ffi.Void> process,
  ffi.Pointer<_FileTime> creationTime,
  ffi.Pointer<_FileTime> exitTime,
  ffi.Pointer<_FileTime> kernelTime,
  ffi.Pointer<_FileTime> userTime,
);

typedef _GlobalMemoryStatusNative = ffi.Int32 Function(
  ffi.Pointer<_MemoryStatusEx> status,
);
typedef _GlobalMemoryStatusDart = int Function(
  ffi.Pointer<_MemoryStatusEx> status,
);

typedef _ProcessAvailableMemoryNative = ffi.Size Function();
typedef _ProcessAvailableMemoryDart = int Function();

final class _FileTime extends ffi.Struct {
  @ffi.Uint32()
  external int low;

  @ffi.Uint32()
  external int high;
}

final class _MemoryStatusEx extends ffi.Struct {
  @ffi.Uint32()
  external int length;

  @ffi.Uint32()
  external int memoryLoad;

  @ffi.Uint64()
  external int totalPhysical;

  @ffi.Uint64()
  external int availablePhysical;

  @ffi.Uint64()
  external int totalPageFile;

  @ffi.Uint64()
  external int availablePageFile;

  @ffi.Uint64()
  external int totalVirtual;

  @ffi.Uint64()
  external int availableVirtual;

  @ffi.Uint64()
  external int availableExtendedVirtual;
}
