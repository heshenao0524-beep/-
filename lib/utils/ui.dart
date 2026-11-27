import 'app_logger.dart';

void logUiError(String operation, Object error, StackTrace stackTrace) {
  AppLogger.error(operation, error: error, stackTrace: stackTrace);
}
