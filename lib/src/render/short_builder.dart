import 'dart:io';

import 'dart:math';

import '../config/app_config.dart';
import '../core/logger.dart';
import '../core/paths.dart';
import '../core/retry.dart';
import '../footage/clip_scorer.dart';
import '../footage/clip_selector.dart';
import '../footage/pixabay_client.dart';
import '../footage/pexels_client.dart';
import '../models/script.dart';
import '../voice/tts_provider.dart';
import 'ffmpeg.dart';
import 'video_renderer.dart';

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
    this.selector,
    this.pixabay,
  });

  final ProjectPaths paths;
  final PexelsClient pexels;

  /// A second library, searched alongside Pexels. Optional: without a key the
  /// pipeline works exactly as before, just with fewer candidates to choose
  /// between.
  final PixabayClient? pixabay;
  final TtsProvider tts;
  final Ffmpeg ffmpeg;
  final Logger log;
  final RenderConfig render;

  /// When set, the model re-ranks the shortlist instead of trusting word
  /// overlap alone. Null keeps the cheap, offline behaviour.
  final LlmClipSelector? selector;

  /// [publishTitle] names the output file, since that is the title YouTube
  /// pre-fills from it.
  Future<String> build(Script script, {String? publishTitle}) async {
    final workDir = paths.workDirForScript(script.id);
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

      final clipPath = await _fetchClip(
        scene,
        neededSeconds: voice.seconds,
        usedClipIds: usedClipIds,
      );
      if (clipPath == null) {
        log.warn('Scene ${scene.index}: no usable clip, using black frame.');
      }

      scenes.add(RenderScene(
        index: scene.index,
        voice: voice,
        clipPath: clipPath,
      ));
    }

    final spoken = scenes.fold<double>(0, (sum, s) => sum + s.voice.seconds);
    log.info('Narration runs ${spoken.toStringAsFixed(1)}s '
        '(estimate was ${script.estimatedSeconds.toStringAsFixed(1)}s)');

    final output =
        paths.videoFileForScript(script.id, title: publishTitle);
    return VideoRenderer(
      workDir: workDir,
      log: log,
      ffmpeg: ffmpeg,
      motion: render.motion,
      transitionSeconds: render.transitionSeconds,
      subtitleMarginV: render.subtitleMarginV,
      subtitleStyle: render.subtitleStyle,
      subtitleFontSize: render.subtitleFontSize,
      musicPath: render.musicEnabled ? _pickMusic(script.id) : null,
      musicVolume: render.musicVolume,
    ).render(scenes: scenes, outputPath: output);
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
    final candidates = <ScoredClip>[];

    for (final query in scene.searchQueries) {
      final found = <StockClip>[];

      // One library failing must not cost the scene the other one's results.
      try {
        found.addAll(await withRetry(
          () => pexels.search(query, perPage: 15),
          maxAttempts: 3,
          log: log,
          label: 'pexels "$query"',
        ));
      } on PermanentFailure catch (e) {
        log.warn('Pexels search failed for "$query": ${e.message}');
      }

      final second = pixabay;
      if (second != null) {
        try {
          found.addAll(await withRetry(
            () => second.search(query, perPage: 15),
            maxAttempts: 3,
            log: log,
            label: 'pixabay "$query"',
          ));
        } on PermanentFailure catch (e) {
          log.warn('Pixabay search failed for "$query": ${e.message}');
        }
      }

      for (final clip in found) {
        if (usedClipIds.contains(clip.key)) continue;
        candidates.add(ScoredClip(
          clip: clip,
          query: query,
          score: ClipScorer.score(clip, query, neededSeconds: neededSeconds),
        ));
      }
    }

    if (candidates.isEmpty) return null;
    candidates.sort((a, b) => b.score.compareTo(a.score));

    final chooser = selector;
    final chosen = chooser == null
        ? candidates.first
        : await chooser.choose(scene: scene, candidates: candidates);

    if (chosen == null) {
      log.warn('Scene ${scene.index}: nothing suitable found among '
          '${candidates.length} candidates.');
      return null;
    }

    final best = chosen;
    if (chooser == null && !best.isRelevant) {
      // Better a loosely related shot than a black frame, but say so — this
      // is the scene a human would want to replace by hand.
      log.warn('Scene ${scene.index}: no clearly matching footage '
          '(best "${best.clip.slug}" scored '
          '${best.score.toStringAsFixed(2)}).');
    }

    final target =
        '${paths.footageDir}/${best.clip.source}_${best.clip.id}.mp4';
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
    log.debug('Scene ${scene.index}: "${best.query}" -> ${best.clip.slug} '
        '(score ${best.score.toStringAsFixed(2)}, '
        '${best.clip.durationSeconds}s)');
    return target;
  }
}
