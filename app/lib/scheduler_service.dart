import 'dart:io';

import 'package:flutter/foundation.dart';

/// What the background upload job is doing, if anything.
///
/// The job itself is a launchd agent running a compiled copy of the CLI every
/// so often. The window does not do the uploading in that case — it installs,
/// inspects and removes the thing that does, so that closing the window, or
/// the laptop, does not end the queue.
class SchedulerService extends ChangeNotifier {
  SchedulerService({required this.projectRoot});

  final String projectRoot;

  static const _label = 'com.shortsfactory.publish';

  /// Whether the agent is installed and loaded.
  bool installed = false;

  /// Minutes between runs, read back off the installed job.
  int everyMinutes = 60;

  /// How many videos one run will send.
  int perRun = 2;

  /// The privacy the installed job uploads with.
  String privacy = 'public';

  /// The last few lines the job printed, newest last.
  List<String> lastRun = const [];

  /// macOS withholds Desktop, Documents and Downloads from background jobs.
  /// When that is what went wrong, the fix is a manual grant and the window
  /// has to say so rather than showing an empty log.
  bool blockedByPrivacy = false;

  /// Set while an install or removal is in flight.
  bool busy = false;

  String get binaryPath => '$projectRoot/bin/shorts-factory';
  String get _logPath => '$projectRoot/logs/scheduled-publish.log';
  String get _script => '$projectRoot/tool/schedule_publishing.sh';

  Future<void> refresh() async {
    final print = await Process.run(
      'launchctl',
      ['print', 'gui/${_uid()}/$_label'],
    );
    installed = print.exitCode == 0;

    if (installed) {
      final text = print.stdout.toString();
      final interval =
          RegExp(r'run interval\s*=\s*(\d+)').firstMatch(text);
      if (interval != null) {
        everyMinutes = (int.parse(interval.group(1)!) / 60).round();
      }
      // The arguments are the record of what was installed, so the window
      // shows the job that exists rather than the last one it was asked for.
      final maxUploads =
          RegExp(r'--max-uploads\s*\n?\s*(\d+)').firstMatch(text);
      if (maxUploads != null) perRun = int.parse(maxUploads.group(1)!);
      for (final option in ['public', 'unlisted', 'private']) {
        if (text.contains(option)) {
          privacy = option;
          break;
        }
      }
    }

    final log = File(_logPath);
    if (log.existsSync()) {
      final lines = log
          .readAsStringSync()
          .split('\n')
          .map(_stripAnsi)
          .where((l) => l.trim().isNotEmpty)
          .toList();
      lastRun = lines.length > 6 ? lines.sublist(lines.length - 6) : lines;
      blockedByPrivacy = lines
          .any((l) => l.toLowerCase().contains('operation not permitted'));
    } else {
      lastRun = const [];
      blockedByPrivacy = false;
    }

    notifyListeners();
  }

  /// Installs or replaces the job. Returns what the installer printed, so a
  /// failure is shown rather than swallowed.
  Future<String> install({
    required int everyMinutes,
    required int perRun,
    required String privacy,
  }) async {
    busy = true;
    notifyListeners();

    try {
      final result = await Process.run(
        'bash',
        [_script, 'install', '$everyMinutes', '$perRun', privacy],
        workingDirectory: projectRoot,
      );
      return '${result.stdout}${result.stderr}'.trim();
    } on ProcessException catch (e) {
      return 'Could not run the installer: ${e.message}';
    } finally {
      busy = false;
      await refresh();
    }
  }

  Future<String> uninstall() async {
    busy = true;
    notifyListeners();

    try {
      final result = await Process.run(
        'bash',
        [_script, 'uninstall'],
        workingDirectory: projectRoot,
      );
      return '${result.stdout}${result.stderr}'.trim();
    } on ProcessException catch (e) {
      return 'Could not run the installer: ${e.message}';
    } finally {
      busy = false;
      await refresh();
    }
  }

  /// Runs the job once now, so "does this work" is answerable in one click
  /// rather than in an hour.
  Future<void> runNow() async {
    busy = true;
    notifyListeners();
    try {
      File(_logPath)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('');
      await Process.run(
        'launchctl',
        ['kickstart', '-k', 'gui/${_uid()}/$_label'],
      );
      // The run is short but not instant, and reading the log too early
      // shows the previous run's tail as though it were this one's.
      await Future<void>.delayed(const Duration(seconds: 5));
    } finally {
      busy = false;
      await refresh();
    }
  }

  static int _uid() => int.parse(
        Platform.environment['UID'] ??
            Process.runSync('id', ['-u']).stdout.toString().trim(),
      );

  static String _stripAnsi(String line) =>
      line.replaceAll(RegExp(r'\x1B\[[0-9;]*m'), '');
}
