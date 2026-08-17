import 'dart:io';

import 'package:path/path.dart' as p;

/// Every filesystem location the app touches, resolved from the project root.
class ProjectPaths {
  ProjectPaths(this.root);

  factory ProjectPaths.fromCurrentDirectory() =>
      ProjectPaths(Directory.current.path);

  final String root;

  String get configFile => p.join(root, 'config', 'config.yaml');
  String get envFile => p.join(root, '.env');

  String get outputDir => p.join(root, 'output');
  String get stateDir => p.join(outputDir, 'state');
  String get metadataDir => p.join(outputDir, 'metadata');
  String get draftsDir => p.join(outputDir, 'drafts');
  String get finalDir => p.join(outputDir, 'final');

  /// Finished batches, filed by date and topic so a new run cannot destroy
  /// them.
  String get archiveDir => p.join(outputDir, 'archive');

  String get cacheDir => p.join(root, 'cache');
  String get musicDir => p.join(assetsDir, 'music');

  /// Local Kokoro install: its own virtual environment and bridge script.
  String get kokoroVenv => p.join(root, 'tool', 'kokoro-env');
  String get kokoroPython => p.join(kokoroVenv, 'bin', 'python');
  String get kokoroBridge => p.join(root, 'tool', 'kokoro_tts.py');
  String get logsDir => p.join(root, 'logs');
  String get assetsDir => p.join(root, 'assets');

  /// Raw, unfiltered ideas — the resume checkpoint for the ideas stage.
  String get rawIdeasFile => p.join(stateDir, 'ideas_raw.json');

  /// Scored + deduplicated + selected ideas — input for the script stage.
  String get selectedIdeasFile => p.join(metadataDir, 'ideas_selected.json');

  /// Generated scripts — the resume checkpoint for the scripts stage.
  String get rawScriptsFile => p.join(stateDir, 'scripts.json');

  /// Validated scripts — input for the footage stage.
  String get scriptsFile => p.join(metadataDir, 'scripts.json');

  /// Downloaded stock clips, keyed by provider id so reruns reuse them
  /// instead of spending API quota.
  String get footageDir => p.join(cacheDir, 'footage');

  /// Scratch space for one script's segments, voice track and subtitles.
  String workDirForScript(int scriptId) =>
      p.join(draftsDir, 'script_$scriptId');

  /// OAuth refresh token for the YouTube channel. Gitignored: it is a
  /// standing key to the account.
  String get youtubeTokenFile => p.join(root, '.youtube-token.json');

  /// Videos already on the channel, so a rerun cannot publish a duplicate.
  String get publishedFile => p.join(metadataDir, 'published.json');

  /// Footage chosen for each scene, decided before anything is rendered.
  String get footagePlanFile => p.join(stateDir, 'footage_plan.json');

  /// Topics and titles from every batch so far.
  ///
  /// Outside the metadata folder deliberately: that folder is archived when a
  /// new batch starts, and a memory archived with the batch cannot stop the
  /// next run from repeating it.
  String get topicHistoryFile => p.join(outputDir, 'topic_history.json');

  /// Every upload ever made, across all batches.
  ///
  /// Deliberately outside the metadata folder: that folder is archived when a
  /// new batch starts, and an archived counter would reset the daily tally
  /// while Google's own tally keeps running until midnight Pacific.
  String get uploadHistoryFile => p.join(outputDir, 'upload_history.json');

  /// Which rendered videos were approved for publishing.
  String get approvalsFile => p.join(metadataDir, 'approvals.json');

  /// Titles, descriptions and hashtags for upload.
  String get youtubeMetadataFile => p.join(metadataDir, 'youtube.json');

  /// The finished vertical MP4.
  ///
  /// Named after the title it will be published under, because YouTube
  /// pre-fills the title field from the file name — so the name doing double
  /// duty saves a copy-paste per upload. Falls back to the script id when no
  /// title is available yet.
  String videoFileForScript(int scriptId, {String? title}) {
    final name = safeFileName(title ?? '');
    return p.join(finalDir, name.isEmpty ? 'short_$scriptId.mp4' : '$name.mp4');
  }

  /// Long horizontal videos, kept apart from the shorts.
  ///
  /// They are made one at a time and never belong to a batch, so putting them
  /// in output/final would make them targets of the archive step that files a
  /// finished batch away.
  String get longDir => p.join(outputDir, 'long');

  /// The finished long video, and the files that ship with it.
  String longVideoFile(String title) {
    final name = safeFileName(title);
    return p.join(longDir, '${name.isEmpty ? "long_video" : name}.mp4');
  }

  /// Scratch space for a long video's segments and voice.
  String get longWorkDir => p.join(draftsDir, 'long');

  /// Turns a title into a file name that survives macOS, Windows and being
  /// dragged into a browser.
  static String safeFileName(String title, {int maxLength = 110}) {
    var name = title;

    // Characters that are illegal or awkward in a path on some platform.
    name = name.replaceAll(RegExp(r'[/\\:*?"<>|]'), ' ');
    // Control characters would make the name unusable in a shell.
    name = name.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), ' ');
    name = name.replaceAll(RegExp(r'\s+'), ' ').trim();

    if (name.length > maxLength) {
      // Cut on a word boundary so the name still reads as a sentence.
      final cut = name.substring(0, maxLength);
      final lastSpace = cut.lastIndexOf(' ');
      name = (lastSpace > maxLength ~/ 2 ? cut.substring(0, lastSpace) : cut)
          .trim();
    }

    // A leading dot hides the file; a trailing dot is stripped by Windows.
    name = name.replaceAll(RegExp(r'^\.+|\.+$'), '').trim();
    return name;
  }

  String logFileFor(DateTime when) {
    final stamp = when
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');
    return p.join(logsDir, 'run-$stamp.log');
  }

  void ensureDirectories() {
    for (final dir in [
      stateDir,
      metadataDir,
      draftsDir,
      finalDir,
      cacheDir,
      logsDir,
    ]) {
      Directory(dir).createSync(recursive: true);
    }
  }
}
