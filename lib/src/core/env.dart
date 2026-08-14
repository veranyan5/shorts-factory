import 'dart:io';

/// Minimal `.env` reader. Values already present in the real process
/// environment win, so CI/shell exports override the file.
class Env {
  Env._(this._values);

  final Map<String, String> _values;

  static Env load(String envFilePath) {
    final values = <String, String>{};
    final file = File(envFilePath);

    if (file.existsSync()) {
      for (final rawLine in file.readAsLinesSync()) {
        final line = rawLine.trim();
        if (line.isEmpty || line.startsWith('#')) continue;

        final separator = line.indexOf('=');
        if (separator <= 0) continue;

        final key = line.substring(0, separator).trim();
        var value = line.substring(separator + 1).trim();

        // Strip a single pair of surrounding quotes, if present.
        if (value.length >= 2 &&
            ((value.startsWith('"') && value.endsWith('"')) ||
                (value.startsWith("'") && value.endsWith("'")))) {
          value = value.substring(1, value.length - 1);
        }
        if (value.isNotEmpty) values[key] = value;
      }
    }

    // Process environment takes precedence over the file.
    for (final entry in Platform.environment.entries) {
      if (entry.value.isNotEmpty) values[entry.key] = entry.value;
    }

    return Env._(values);
  }

  String? operator [](String key) => _values[key];

  bool has(String key) => (_values[key] ?? '').isNotEmpty;

  /// Throws a readable error instead of sending an unauthenticated request.
  String require(String key, {required String hint}) {
    final value = _values[key];
    if (value == null || value.isEmpty) {
      throw MissingEnvKeyException(key, hint);
    }
    return value;
  }
}

class MissingEnvKeyException implements Exception {
  MissingEnvKeyException(this.key, this.hint);

  final String key;
  final String hint;

  @override
  String toString() => 'Missing $key in .env — $hint';
}
