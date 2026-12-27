import 'dart:developer' as developer;

/// Injectable logger so tests can silence output.
abstract class GraphCashLogger {
  void info(String message);
  void warning(String message);
  void error(String message, [Object? error, StackTrace? stackTrace]);
}

/// Default logger. Writes to dart:developer log with name 'GraphCash'.
class DevGraphCashLogger implements GraphCashLogger {
  const DevGraphCashLogger();

  @override
  void info(String message) =>
      developer.log(message, name: 'GraphCash', level: 800);

  @override
  void warning(String message) =>
      developer.log(message, name: 'GraphCash', level: 900);

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) =>
      developer.log(
        message,
        name: 'GraphCash',
        level: 1000,
        error: error,
        stackTrace: stackTrace,
      );
}

/// No-op logger for tests.
class SilentGraphCashLogger implements GraphCashLogger {
  const SilentGraphCashLogger();
  @override
  void info(String message) {}
  @override
  void warning(String message) {}
  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {}
}
