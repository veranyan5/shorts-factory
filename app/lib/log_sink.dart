import 'package:flutter/foundation.dart';

/// Collects log lines for the panel in the window.
///
/// A window has no terminal behind it. Without somewhere to read what the
/// pipeline said, the first unexplained failure sends the user back to the
/// shell — which defeats the point of having a window.
class LogSink extends ChangeNotifier {
  final List<String> lines = [];

  /// Old lines are dropped rather than kept forever: this is for reading what
  /// just happened, not for archiving. The run log on disk is the archive.
  static const _limit = 500;

  void write(String line) {
    lines.add(line);
    if (lines.length > _limit) {
      lines.removeRange(0, lines.length - _limit);
    }
    notifyListeners();
  }

  void clear() {
    lines.clear();
    notifyListeners();
  }
}
