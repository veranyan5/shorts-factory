import 'dart:io';

import '../core/retry.dart';

/// Locates the best available FFmpeg and reports what it can do.
///
/// Homebrew's default `ffmpeg` bottle ships **without** libass, so it cannot
/// draw text into a frame. The `ffmpeg-full` bottle can, but installs
/// keg-only and never reaches PATH. Rather than ask the user to relink
/// system packages, we look for the capable build first and fall back to
/// whatever PATH offers.
class Ffmpeg {
  Ffmpeg._({
    required this.ffmpegPath,
    required this.ffprobePath,
    required this.canBurnSubtitles,
  });

  final String ffmpegPath;
  final String ffprobePath;

  /// True when this build has libass, i.e. subtitles can be rendered into
  /// the picture instead of shipped as a separate track.
  final bool canBurnSubtitles;

  static Ffmpeg? _cached;

  /// Directories checked before PATH, best first.
  static const _preferredPrefixes = [
    '/opt/homebrew/opt/ffmpeg-full/bin',
    '/usr/local/opt/ffmpeg-full/bin',
  ];

  static Future<Ffmpeg> resolve() async {
    final cached = _cached;
    if (cached != null) return cached;

    final candidates = <String>[
      for (final prefix in _preferredPrefixes) '$prefix/ffmpeg',
      'ffmpeg',
    ];

    String? fallback;
    for (final candidate in candidates) {
      if (!await _exists(candidate)) continue;
      fallback ??= candidate;

      if (await _hasSubtitlesFilter(candidate)) {
        return _cached = Ffmpeg._(
          ffmpegPath: candidate,
          ffprobePath: _siblingProbe(candidate),
          canBurnSubtitles: true,
        );
      }
    }

    if (fallback == null) {
      throw PermanentFailure(
        'ffmpeg not found. Install it with: brew install ffmpeg-full',
      );
    }

    return _cached = Ffmpeg._(
      ffmpegPath: fallback,
      ffprobePath: _siblingProbe(fallback),
      canBurnSubtitles: false,
    );
  }

  /// ffprobe always sits next to the ffmpeg binary it shipped with — using a
  /// mismatched pair is how you get "duration: N/A" on a valid file.
  static String _siblingProbe(String ffmpegPath) {
    if (ffmpegPath == 'ffmpeg') return 'ffprobe';
    final base = ffmpegPath.substring(0, ffmpegPath.length - 'ffmpeg'.length);
    return '${base}ffprobe';
  }

  static Future<bool> _exists(String path) async {
    if (path == 'ffmpeg') {
      final result = await Process.run('which', ['ffmpeg']);
      return result.exitCode == 0;
    }
    return File(path).existsSync();
  }

  static Future<bool> _hasSubtitlesFilter(String path) async {
    try {
      final result = await Process.run(path, ['-hide_banner', '-filters']);
      if (result.exitCode != 0) return false;
      return result.stdout.toString().contains(RegExp(r'\bsubtitles\b'));
    } on ProcessException {
      return false;
    }
  }

  /// Runs FFmpeg and turns a non-zero exit into a readable failure.
  Future<void> run(List<String> args, String label) async {
    final result = await Process.run(ffmpegPath, args);
    if (result.exitCode != 0) {
      final stderr = result.stderr.toString();
      final tail =
          stderr.length > 800 ? stderr.substring(stderr.length - 800) : stderr;
      throw PermanentFailure('$label failed (exit ${result.exitCode}):\n$tail');
    }
  }

  /// Reads a media file's duration in seconds.
  Future<double> probeDuration(String path) async {
    final result = await Process.run(ffprobePath, [
      '-v', 'error',
      '-show_entries', 'format=duration',
      '-of', 'default=noprint_wrappers=1:nokey=1',
      path,
    ]);

    if (result.exitCode != 0) {
      throw PermanentFailure('ffprobe failed for $path: ${result.stderr}');
    }

    final seconds = double.tryParse(result.stdout.toString().trim());
    if (seconds == null || seconds <= 0) {
      throw PermanentFailure('ffprobe returned no duration for $path.');
    }
    return seconds;
  }

  /// How long [path] stays black at its very start.
  ///
  /// Plenty of stock clips fade in from black. Taken from position zero, that
  /// fade becomes the opening of a scene — indistinguishable, to a viewer,
  /// from a video that failed to render.
  ///
  /// Returns 0 when the clip opens on a picture, or when detection fails:
  /// a probe that cannot answer must not be able to skip footage.
  Future<double> leadingBlackSeconds(String path) async {
    final result = await Process.run(ffmpegPath, [
      '-i', path,
      '-vf', 'blackdetect=d=0.2:pix_th=0.10',
      '-an',
      '-f', 'null',
      '-',
    ]);

    return parseLeadingBlack(result.stderr.toString());
  }

  /// Reads the leading black run out of blackdetect's output.
  ///
  /// Only a run starting at zero counts. Black in the middle of a clip is
  /// part of the footage — a cut, a blink, a dark room — and skipping to
  /// after it would throw away the shot the scene was chosen for.
  static double parseLeadingBlack(String stderr) {
    for (final match in RegExp(
      r'black_start:([0-9.]+)\s+black_end:([0-9.]+)',
    ).allMatches(stderr)) {
      final start = double.tryParse(match.group(1) ?? '') ?? -1;
      if (start > 0.05) continue;

      final end = double.tryParse(match.group(2) ?? '') ?? 0;
      return end > 0 ? end : 0;
    }
    return 0;
  }

  String get describe => canBurnSubtitles
      ? '$ffmpegPath (libass: subtitles burned in)'
      : '$ffmpegPath (no libass: subtitles as a separate track)';
}
