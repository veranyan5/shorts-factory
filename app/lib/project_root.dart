import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Finds the project the app should read.
///
/// The app is a second front end over a directory the CLI also writes, so it
/// has to be pointed at one rather than owning it. Four ways, in order: a
/// folder chosen before and remembered, an environment override, a walk up
/// from the working directory, and finally asking.
///
/// The walk-up only helps when the app is started from inside the project, as
/// `flutter run` does. A packaged .app starts at the filesystem root, which is
/// why remembering matters.
class ProjectRoot {
  const ProjectRoot._();

  static const _marker = 'config/config.yaml';
  static const _envVar = 'SHORTS_FACTORY_ROOT';

  /// Returns the project directory, or null when none is known yet.
  static String? resolve() {
    final remembered = _readRemembered();
    if (remembered != null && looksLikeProject(remembered)) return remembered;

    final fromEnv = Platform.environment[_envVar];
    if (fromEnv != null && looksLikeProject(fromEnv)) return fromEnv;

    var dir = Directory.current.path;
    for (var depth = 0; depth < 5; depth++) {
      if (looksLikeProject(dir)) return dir;
      final parent = p.dirname(dir);
      if (parent == dir) break;
      dir = parent;
    }
    return null;
  }

  /// Opens the system folder chooser and remembers what was picked.
  ///
  /// Uses the macOS scripting bridge rather than a picker package: one dialog
  /// does not justify a dependency, and this is the same panel every other
  /// application shows.
  static Future<String?> choose() async {
    final result = await Process.run('osascript', [
      '-e',
      'POSIX path of (choose folder with prompt '
          '"Choose the Shorts Factory project folder")',
    ]);

    if (result.exitCode != 0) return null;

    final path = result.stdout.toString().trim();
    if (path.isEmpty) return null;

    // A trailing slash comes back from osascript and would double up in every
    // path built from it.
    final cleaned = path.endsWith('/') && path.length > 1
        ? path.substring(0, path.length - 1)
        : path;

    if (!looksLikeProject(cleaned)) return null;

    remember(cleaned);
    return cleaned;
  }

  /// Whether [dir] holds a project rather than some other folder.
  static bool looksLikeProject(String dir) =>
      File(p.join(dir, _marker)).existsSync();

  /// Where the chosen folder is stored between runs.
  static String settingsFile() {
    final home = Platform.environment['HOME'] ?? '.';
    return p.join(
      home,
      'Library',
      'Application Support',
      'shorts_factory_app',
      'settings.json',
    );
  }

  static void remember(String dir) {
    final file = File(settingsFile());
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode({'project_root': dir}));
  }

  static String? _readRemembered() {
    final file = File(settingsFile());
    if (!file.existsSync()) return null;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return null;
      final path = decoded['project_root']?.toString();
      return (path == null || path.isEmpty) ? null : path;
    } on FormatException {
      return null;
    }
  }
}
