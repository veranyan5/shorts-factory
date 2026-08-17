import 'dart:io';

import 'dart:math';

import '../config/app_config.dart';
import '../core/logger.dart';
import '../core/paths.dart';
import '../core/retry.dart';
import '../footage/clip_scorer.dart';
import '../footage/footage_plan.dart';
import '../footage/footage_scout.dart';
import '../footage/pexels_client.dart';
import '../models/script.dart';
import '../voice/tts_provider.dart';
import 'ffmpeg.dart';
import 'video_renderer.dart';

/// A finished video, and what it took.
class BuiltVideo {
  const BuiltVideo({required this.path, required this.sceneSeconds});

  final String path;

  /// How long each scene runs, measured from the synthesized voice rather
  /// than estimated from word counts. A long video's chapter marks are built
  /// from these, and an estimate would put them in the wrong place by the
  /// third chapter.
  final List<double> sceneSeconds;

  double get seconds => sceneSeconds.fold(0, (sum, s) => sum + s);
}

/// Turns one validated script into a finished short.
///
/// Order matters: the voice is synthesized first, because its real duration
/// is what every later step is cut against. Footage is fitted to the voice,
/// never the other way round.
class ShortBuilder {
  ShortBuilder({
    required this.paths,
    required this.pexels,
    required this.tts,
    required this.ffmpeg,
    required this.log,
    required this.render,
    required this.scout,
  });

  final ProjectPaths paths;
  final PexelsClient pexels;

  /// Finds the clip for each scene. Shared with the pre-render check, so both
  /// agree on the same footage.
  final FootageScout scout;
  final TtsProvider tts;
  final Ffmpeg ffmpeg;
  final Logger log;
  final RenderConfig render;

  /// [publishTitle] names the output file, since that is the title YouTube
  /// pre-fills from it.
  Future<BuiltVideo> build(
    Script script, {
    String? publishTitle,
    ScriptPlan? plan,
    String? outputPath,
    String? workDirOverride,
    int? width,
    int? height,
  }) async {
    // A long video is script #1 of nothing, so it would otherwise scribble
    // over the drafts of a batch's first short.
    final workDir = workDirOverride ?? paths.workDirForScript(script.id);
    final scenes = <RenderScene>[];

    // A clip reused across two scenes reads as a mistake, so each one is
    // claimed for the scene that picks it.
    // Keyed by provider and id together: ids restart per library, so two
    // different videos can share a number.
    final usedClipIds = <String>{};

    for (final scene in script.scenes) {
      log.info('Scene ${scene.index + 1}/${script.scenes.length}: '
          'voice + footage');

      final voice = await _voiceFor(scene, workDir);

      // A plan means the search already happened, and was judged. Searching
      // again could land on a different clip, so what was approved would not
      // be what ships.
      final planned = plan?.scenes
          .where((s) => s.sceneIndex == scene.index && s.hasClip)
          .firstOrNull;

      var clipPath = planned != null
          ? await _downloadPlanned(planned, usedClipIds: usedClipIds)
          : await _fetchClip(
              scene,
              neededSeconds: voice.seconds,
              usedClipIds: usedClipIds,
            );

      // The medium travels in the file name, so a rerun that reads the plan
      // instead of searching still knows what it is looking at.
      var isStill = clipPath != null && _looksLikeStill(clipPath);

      if (clipPath == null) {
        // A black screen is the worst thing this pipeline can publish: it
        // reads as a broken video, not as a stylistic choice. Showing an
        // earlier scene's footage again is visibly a repeat, but it is still
        // a picture, and the narration carries the moment.
        final earlier = scenes
            .map((s) => s.clipPath)
            .whereType<String>()
            .toList();
        if (earlier.isNotEmpty) {
          clipPath = earlier.last;
          isStill = _looksLikeStill(clipPath);
          log.warn('Scene ${scene.index}: no footage found, reusing the '
              'previous scene\'s clip rather than going black.');
        } else {
          log.warn('Scene ${scene.index}: no footage found and nothing to '
              'reuse yet — this scene will be black.');
        }
      }

      // Probed once per scene: a fade-in belongs to the clip, and starting
      // the scene inside it is the same black screen from the viewer's side
      // as having no footage at all.
      var startAt = 0.0;
      if (clipPath != null && !isStill) {
        startAt = await ffmpeg.leadingBlackSeconds(clipPath);
        if (startAt > 0) {
          log.debug('Scene ${scene.index}: clip opens on '
              '${startAt.toStringAsFixed(1)}s of black, starting after it.');
        }
      }

      scenes.add(RenderScene(
        index: scene.index,
        voice: voice,
        clipPath: clipPath,
        clipStartSeconds: startAt,
        isStill: isStill,
      ));
    }

    final spoken = scenes.fold<double>(0, (sum, s) => sum + s.voice.seconds);
    log.info('Narration runs ${spoken.toStringAsFixed(1)}s '
        '(estimate was ${script.estimatedSeconds.toStringAsFixed(1)}s)');

    final output = outputPath ??
        paths.videoFileForScript(script.id, title: publishTitle);
    final path = await VideoRenderer(
      workDir: workDir,
      log: log,
      ffmpeg: ffmpeg,
      width: width ?? 1080,
      height: height ?? 1920,
      motion: render.motion,
      transitionSeconds: render.transitionSeconds,
      subtitleMarginV: render.subtitleMarginV,
      subtitleStyle: render.subtitleStyle,
      subtitleFontSize: render.subtitleFontSize,
      musicPath: render.musicEnabled ? _pickMusic(script.id) : null,
      musicVolume: render.musicVolume,
    ).render(scenes: scenes, outputPath: output);

    return BuiltVideo(
      path: path,
      sceneSeconds: scenes.map((s) => s.voice.seconds).toList(),
    );
  }

  /// Picks a bed from assets/music, keyed to the script id so a rerun of the
  /// same script keeps the same track while a batch varies between videos.
  String? _pickMusic(int scriptId) {
    final dir = Directory(paths.musicDir);
    if (!dir.existsSync()) return null;

    final tracks = dir
        .listSync()
        .whereType<File>()
        .where((f) => const ['.mp3', '.m4a', '.wav', '.aac', '.ogg']
            .any((ext) => f.path.toLowerCase().endsWith(ext)))
        .map((f) => f.path)
        .toList()
      ..sort();

    if (tracks.isEmpty) {
      log.warn('Music is on but assets/music/ is empty — rendering without a '
          'bed. Drop royalty-free tracks there to enable it.');
      return null;
    }

    final track = tracks[Random(scriptId).nextInt(tracks.length)];
    log.debug('Music bed: ${track.split('/').last}');
    return track;
  }

  /// Reuses audio already on disk. Paid TTS is billed per character, so
  /// re-rendering to tweak footage or captions must not re-synthesize a line
  /// that has not changed.
  Future<VoiceClip> _voiceFor(Scene scene, String workDir) async {
    final path = '$workDir/voice_${scene.index}.${tts.fileExtension}';
    final existing = File(path);

    if (existing.existsSync() && existing.lengthSync() > 0) {
      log.debug('Scene ${scene.index}: reusing cached voice track.');
      return VoiceClip(
        index: scene.index,
        path: path,
        seconds: await ffmpeg.probeDuration(path),
        text: scene.text,
      );
    }

    return tts.synthesize(
      index: scene.index,
      text: scene.text,
      outputPath: path,
    );
  }

  /// Searches every query the scene offers, scores all candidates, and takes
  /// the best one.
  ///
  /// Trying queries in order and keeping the first that returned anything —
  /// the obvious approach — does not work here: stock APIs answer every query
  /// with thousands of results, so the first query always "succeeds" and the
  /// more specific alternatives the model wrote are never tried. Worse, the
  /// top hit for "hands weaving vines" is someone sewing fabric indoors: one
  /// word matched, the meaning did not.
  Future<String?> _fetchClip(
    Scene scene, {
    required double neededSeconds,
    required Set<String> usedClipIds,
  }) async {
    final found = await scout.find(
      scene,
      neededSeconds: neededSeconds,
      usedClipIds: usedClipIds,
    );
    final best = found.clip;
    if (best == null) return null;

    return download(best, usedClipIds: usedClipIds);
  }

  /// Keeps a photograph's own format, since ffmpeg decides how to read it
  /// from the extension.
  static String _stillExtension(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('.png')) return '.png';
    return '.jpg';
  }

  /// Whether a downloaded file is a photograph.
  ///
  /// Read from the extension the download gave it rather than carried in
  /// state, so a rerun that skips searching still gets it right.
  static bool _looksLikeStill(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png');
  }

  /// Fetches the clip the pre-render check settled on.
  Future<String?> _downloadPlanned(
    ScenePlan planned, {
    required Set<String> usedClipIds,
  }) {
    // `source:medium:id`, as StockClip.key writes it.
    final parts = planned.clipKey.split(':');
    final source = parts.first;
    final isStill = parts.length > 2 && parts[1] == 'photo';
    final id = int.tryParse(parts.last) ?? 0;

    return download(
      ScoredClip(
        clip: StockClip(
          id: id,
          url: planned.clipUrl,
          pageUrl: '',
          width: 1080,
          height: 1920,
          durationSeconds: 0,
          keywords: planned.slug,
          source: source,
          isStill: isStill,
        ),
        query: '',
        score: planned.score,
      ),
      usedClipIds: usedClipIds,
    );
  }

  /// Downloads an already-chosen clip and returns the local path.
  Future<String?> download(
    ScoredClip best, {
    required Set<String> usedClipIds,
  }) async {
    final target = '${paths.footageDir}/${best.clip.source}_'
        '${best.clip.isStill ? "photo" : "video"}_${best.clip.id}'
        '${best.clip.isStill ? _stillExtension(best.clip.url) : ".mp4"}';
    try {
      await withRetry(
        // Downloading is a plain GET of the clip URL, so whichever client is
        // to hand can fetch either library's file.
        () => pexels.download(best.clip, target),
        maxAttempts: 3,
        log: log,
        label: 'download ${best.clip.id}',
      );
    } on PermanentFailure catch (e) {
      log.warn('Download failed for ${best.clip.id}: ${e.message}');
      return null;
    }

    usedClipIds.add(best.clip.key);
    return target;
  }

}
