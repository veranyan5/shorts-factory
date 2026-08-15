import 'dart:io';

import 'package:path/path.dart' as p;

/// Finds the project the app should read.
///
/// The app is a second front end over a directory the CLI also writes, so it
/// has to be pointed at that directory rather than owning one. Two ways, in
/// order: an explicit environment variable, then a walk up from the working
/// directory looking for the marker every project has.
///
/// A packaged .app starts with the filesystem root as its working directory
/// and will need a remembered folder instead; that is left until packaging.
class ProjectRoot {
  const ProjectRoot._();

  static const _marker = 'config/config.yaml';
  static const _envVar = 'SHORTS_FACTORY_ROOT';

  /// Returns the project directory, or null when none was found.
  static String? resolve() {
    final fromEnv = Platform.environment[_envVar];
    if (fromEnv != null && _looksLikeProject(fromEnv)) return fromEnv;

    var dir = Directory.current.path;
    for (var depth = 0; depth < 5; depth++) {
      if (_looksLikeProject(dir)) return dir;
      final parent = p.dirname(dir);
      if (parent == dir) break;
      dir = parent;
    }
    return null;
  }

  static bool _looksLikeProject(String dir) =>
      File(p.join(dir, _marker)).existsSync();
}
