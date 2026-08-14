import 'dart:io';

enum LogLevel { debug, info, warn, error }

/// Logs to stdout (colored) and, when [logFile] is set, appends to disk so a
/// failed run can be diagnosed after the fact.
class Logger {
  Logger({this.minLevel = LogLevel.info, this.logFile, this.useColor = true});

  final LogLevel minLevel;
  final File? logFile;
  final bool useColor;

  static const _reset = '\x1B[0m';
  static const _colors = {
    LogLevel.debug: '\x1B[90m',
    LogLevel.info: '\x1B[36m',
    LogLevel.warn: '\x1B[33m',
    LogLevel.error: '\x1B[31m',
  };
  static const _labels = {
    LogLevel.debug: 'DEBUG',
    LogLevel.info: 'INFO ',
    LogLevel.warn: 'WARN ',
    LogLevel.error: 'ERROR',
  };

  void debug(String message) => _write(LogLevel.debug, message);
  void info(String message) => _write(LogLevel.info, message);
  void warn(String message) => _write(LogLevel.warn, message);
  void error(String message) => _write(LogLevel.error, message);

  /// Plain user-facing output — no level prefix, always shown.
  void say(String message) {
    stdout.writeln(message);
    _appendToFile(message);
  }

  void _write(LogLevel level, String message) {
    if (level.index < minLevel.index) return;

    final timestamp = DateTime.now().toIso8601String().substring(11, 19);
    final label = _labels[level]!;
    final plain = '[$timestamp] $label $message';

    if (useColor) {
      stdout.writeln('${_colors[level]}[$timestamp] $label$_reset $message');
    } else {
      stdout.writeln(plain);
    }
    _appendToFile(plain);
  }

  void _appendToFile(String line) {
    final file = logFile;
    if (file == null) return;
    try {
      file.writeAsStringSync('$line\n', mode: FileMode.append);
    } on IOException {
      // Logging must never take the run down.
    }
  }
}
