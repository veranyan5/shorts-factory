import 'dart:io';

import 'logger.dart';

/// Holds the Mac awake for as long as a long-running job needs it.
///
/// A paced upload run spends most of its time waiting on purpose, and this
/// machine is set to sleep after a minute of idle on battery and on mains
/// alike. Without an assertion the queue is suspended between uploads and
/// resumes whenever somebody touches the keyboard, which is the opposite of
/// leaving it to run.
///
/// It cannot beat the lid. Closing a MacBook sleeps it regardless of any
/// assertion, unless it is in clamshell mode with power and an external
/// display. What this covers is the case of walking away from an open one.
class KeepAwake {
  KeepAwake._(this._process);

  final Process? _process;

  /// Starts an assertion that lasts until [release], or until this process
  /// exits — whichever comes first.
  ///
  /// `caffeinate -w` is given our own pid rather than a duration, so a crash
  /// or a Ctrl-C releases the machine instead of leaving it awake for hours.
  static Future<KeepAwake> hold(Logger log, {String? because}) async {
    if (!Platform.isMacOS) return KeepAwake._(null);

    try {
      final process = await Process.start(
        'caffeinate',
        ['-i', '-m', '-w', '$pid'],
      );
      log.info('Keeping the Mac awake${because == null ? "" : " $because"}. '
          'Closing the lid still sleeps it.');
      return KeepAwake._(process);
    } on ProcessException catch (e) {
      // Not fatal: the job runs either way, it is just interruptible.
      log.warn('Could not keep the Mac awake (${e.message}) — it may sleep '
          'partway through.');
      return KeepAwake._(null);
    }
  }

  void release() => _process?.kill();
}
