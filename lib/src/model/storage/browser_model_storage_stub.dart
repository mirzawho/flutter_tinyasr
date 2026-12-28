import '../../errors/asr_exception.dart';
import 'browser_model_storage.dart';

Future<BrowserModelStorage> openBrowserModelStorage({
  required BrowserStoragePreference preference,
  BrowserStorageFaultInjector? faultInjector,
}) async => throw const AsrException(
  AsrExceptionCode.unsupportedPlatform,
  'Browser model storage is available only on Web.',
);
