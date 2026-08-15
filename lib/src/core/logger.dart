import 'dart:io';

enum LogLevel { debug, info, warn, error }

/// Logs to stdout (colored) and, when [logFile] is set, appends to disk so a
/// failed run can be diagnosed after the fact.
class Logger {
  Logger({
    this.minLevel = LogLevel.info,
    this.logFile,
    this.useColor = true,
    this.sink,
  });

  final LogLevel minLevel;
  final File? logFile;
  final bool useColor;

  /// Where lines go instead of stdout.
  ///
  /// A window has no terminal to fall back on, and the first puzzling error
  /// would otherwise send the reader to one — which is the very thing a
  /// window is meant to avoid.
  final void Function(String line)? sink;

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
    _emit(message);
    _appendToFile(message);
  }

  void _emit(String line) {
    final out = sink;
    if (out != null) {
      out(line);
      return;
    }
    stdout.writeln(line);
  }

  void _write(LogLevel level, String message) {
    if (level.index < minLevel.index) return;

    final timestamp = DateTime.now().toIso8601String().substring(11, 19);
    final label = _labels[level]!;
    final plain = '[$timestamp] $label $message';

    if (useColor) {
      _emit('${_colors[level]}[$timestamp] $label$_reset $message');
    } else {
      _emit(plain);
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
