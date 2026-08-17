import '../config/app_config.dart';
import '../core/logger.dart';
import '../core/retry.dart';
import '../llm/llm_provider.dart';
import '../models/script.dart';
import '../scripts/script_validator.dart';
import 'long_outline.dart';
import 'long_prompts.dart';

/// A written long video: one script, and where each part of it begins.
class LongScript {
  const LongScript({
    required this.script,
    required this.outline,
    required this.sectionSceneCounts,
    required this.usage,
  });

  final Script script;
  final LongOutline outline;

  /// How many scenes each part turned into, one entry per planned part and
  /// in the same order — zero for a part that could not be written.
  ///
  /// Aligned with the outline rather than compacted, because the count is
  /// what maps a part to its title: drop the failed entries and every chapter
  /// after the gap carries the name of the part before it.
  final List<int> sectionSceneCounts;

  final LlmUsage usage;

  /// The chapters, given the real length of every scene.
  List<Chapter> chaptersFrom(List<double> sceneSeconds) {
    final chapters = <Chapter>[];
    var scene = 0;
    var elapsed = 0.0;

    for (var part = 0; part < sectionSceneCounts.length; part++) {
      // A part nothing was written for has no place in the video, so it gets
      // no mark — a chapter pointing at the next chapter's first second is a
      // heading over somebody else's words.
      if (sectionSceneCounts[part] > 0) {
        chapters.add(Chapter(
          title: outline.sections[part].title,
          // The first mark has to sit at zero or YouTube ignores the lot.
          startSeconds: chapters.isEmpty ? 0 : elapsed,
        ));
      }

      for (var i = 0; i < sectionSceneCounts[part]; i++) {
        if (scene < sceneSeconds.length) elapsed += sceneSeconds[scene];
        scene++;
      }
    }
    return chapters;
  }
}

/// Writes a long video one part at a time, against a plan made first.
///
/// The short-form path asks for a whole script in one request, which works at
/// twenty seconds and does not at six minutes: the coverage rule — that the
/// scenes reproduce the narration word for word — has fifty chances to fail
/// instead of five, and a single failure costs the whole video. A part at a
/// time keeps each request small enough to check, retry and correct on its
/// own, and a part that cannot be written costs one chapter rather than the
/// video.
class LongWriter {
  LongWriter({
    required this.config,
    required this.llm,
    required this.log,
    this.attemptsPerSection = 2,
    double? wordsPerSecond,
  }) : wordsPerSecond = wordsPerSecond ?? config.scripts.wordsPerSecond;

  final AppConfig config;
  final LlmProvider llm;
  final Logger log;

  /// How fast the voice that will read this actually reads.
  ///
  /// Taken from the voice rather than from the config, because the config
  /// setting is one number for every backend and was wrong for the one in
  /// use: six minutes asked for against 2.6 words a second came back as four
  /// minutes and nineteen seconds. Length is the one thing a long video
  /// cannot be casual about — it is what separates it from a Short.
  final double wordsPerSecond;

  /// How many times a part is rewritten before the video goes on without it.
  final int attemptsPerSection;

  /// Scenes run six to ten seconds of speech, so this is what a part's word
  /// count is divided by to know how many to expect.
  static const secondsPerScene = 8.0;

  Future<LongScript?> write({
    required String subject,
    required int totalSeconds,
  }) async {
    var usage = const LlmUsage();

    final outlineResult = await _outline(subject);
    if (outlineResult == null) return null;
    usage = usage + outlineResult.$2;

    final outline = outlineResult.$1;
    log.say('');
    log.say('"${outline.subject}" — ${outline.sections.length} parts');
    for (var i = 0; i < outline.sections.length; i++) {
      log.say('  ${i + 1}. ${outline.sections[i].title}');
    }
    log.say('');

    final wordsPerSection =
        (totalSeconds * wordsPerSecond / outline.sections.length).round();

    final scenes = <Scene>[];
    final narration = StringBuffer();
    final counts = <int>[];
    var previousEnding = '';

    for (var i = 0; i < outline.sections.length; i++) {
      log.info('Part ${i + 1}/${outline.sections.length} — '
          '"${outline.sections[i].title}"');

      final part = await _section(
        outline: outline,
        index: i,
        words: wordsPerSection,
        previousEnding: previousEnding,
      );

      if (part == null) {
        // One missing part leaves a video that still runs and still makes
        // sense — the parts are written to stand in order, not to depend on
        // each other's sentences. Losing all of them to one failure would
        // not.
        log.warn('Part ${i + 1} could not be written — the video goes on '
            'without it.');
        // Recorded as empty rather than skipped, so the parts that were
        // written keep their own titles.
        counts.add(0);
        continue;
      }

      usage = usage + part.$2;
      final written = part.$1;

      counts.add(written.scenes.length);
      for (final scene in written.scenes) {
        scenes.add(Scene(
          index: scenes.length,
          text: scene.text,
          description: scene.description,
          footageType: scene.footageType,
          searchQueries: scene.searchQueries,
        ));
      }

      if (narration.isNotEmpty) narration.write(' ');
      narration.write(written.narration.trim());
      previousEnding = _lastSentence(written.narration);
    }

    if (scenes.isEmpty) {
      log.error('Not one part of the video could be written.');
      return null;
    }

    final script = Script(
      id: 1,
      ideaId: 1,
      title: outline.subject,
      narration: narration.toString(),
      scenes: scenes,
    ).withDerivedTimings(wordsPerSecond);

    log.info('Wrote ${scenes.length} scenes, about '
        '${(script.estimatedSeconds / 60).toStringAsFixed(1)} minutes '
        '(usage: $usage)');

    return LongScript(
      script: script,
      outline: outline,
      sectionSceneCounts: counts,
      usage: usage,
    );
  }

  Future<(LongOutline, LlmUsage)?> _outline(String subject) async {
    final LlmResult result;
    try {
      result = await withRetry(
        () => llm.generateJson(LlmRequest(
          system: LongPrompts.outlineSystem(
            language: config.language,
            audience: config.audience,
          ),
          prompt: LongPrompts.outlineFor(subject: subject),
          jsonSchema: LongPrompts.outlineSchema(),
          maxTokens: config.llm.maxTokens,
        )),
        maxAttempts: config.network.retryCount,
        log: log,
        label: 'outline',
      );
    } on PermanentFailure catch (e) {
      log.error('Could not plan the video: ${e.message}');
      return null;
    }

    final outline = LongOutline.tryParse(result.json);
    if (outline == null) {
      log.error('The plan came back unusable — no parts to write.');
      return null;
    }
    return (outline, result.usage);
  }

  /// Writes one part, correcting it against the validator's complaints.
  Future<(_Written, LlmUsage)?> _section({
    required LongOutline outline,
    required int index,
    required int words,
    required String previousEnding,
  }) async {
    final expectedScenes =
        (words / wordsPerSecond / secondsPerScene).round().clamp(2, 40);

    // The same rules the short-form path enforces, measured against this part
    // rather than a whole video: a part is a script in every way that the
    // renderer cares about.
    final validator = ScriptValidator(
      scripts: ScriptsConfig(
        minScenes: (expectedScenes / 2).floor().clamp(2, 40),
        maxScenes: expectedScenes * 2,
        minQueriesPerScene: config.scripts.minQueriesPerScene,
        maxQueriesPerScene: config.scripts.maxQueriesPerScene,
        wordsPerSecond: wordsPerSecond,
        durationTolerance: 1.6,
        bannedOpeners: index == 0 ? config.scripts.bannedOpeners : const [],
        callToAction: false,
      ),
      video: VideoConfig(
        durationSeconds: (words / wordsPerSecond).round(),
        resolution: config.video.resolution,
        fps: config.video.fps,
      ),
    );

    var prompt = LongPrompts.sectionFor(
      outline: outline,
      index: index,
      words: words,
      scripts: config.scripts,
      previousEnding: previousEnding,
    );

    var usage = const LlmUsage();

    for (var attempt = 1; attempt <= attemptsPerSection; attempt++) {
      final LlmResult result;
      try {
        result = await withRetry(
          () => llm.generateJson(LlmRequest(
            system: LongPrompts.sectionSystem(
              language: config.language,
              audience: config.audience,
            ),
            prompt: prompt,
            jsonSchema: LongPrompts.sectionSchema(),
            maxTokens: config.llm.maxTokens,
          )),
          maxAttempts: config.network.retryCount,
          log: log,
          label: 'part ${index + 1} attempt $attempt',
        );
      } on PermanentFailure catch (e) {
        log.warn('Part ${index + 1} attempt $attempt failed: ${e.message}');
        return null;
      }

      usage = usage + result.usage;
      final written = _parse(result.json);
      if (written == null) {
        log.warn('Part ${index + 1} attempt $attempt came back unusable.');
        continue;
      }

      final problems = validator.validate(
        Script(
          id: index + 1,
          ideaId: index + 1,
          title: outline.sections[index].title,
          narration: written.narration,
          scenes: written.scenes,
        ).withDerivedTimings(wordsPerSecond),
      );

      if (problems.isEmpty) return (written, usage);

      log.warn('Part ${index + 1} attempt $attempt rejected: '
          '${problems.join("; ")}');
      if (attempt < attemptsPerSection) {
        prompt = _correction(prompt, problems);
      }
    }

    return null;
  }

  static String _correction(String previous, List<String> problems) {
    final buffer = StringBuffer(previous)
      ..writeln()
      ..writeln('Your previous attempt was rejected for these reasons:');
    for (final problem in problems) {
      buffer.writeln('- $problem');
    }
    return (buffer
          ..writeln()
          ..writeln('Write this part again, fixing every point above. Pay '
              'particular attention to copying narration fragments into '
              'scene text verbatim.'))
        .toString();
  }

  _Written? _parse(Map<String, dynamic> json) {
    final narration = json['narration']?.toString().trim() ?? '';
    final raw = json['scenes'];
    if (narration.isEmpty || raw is! List) return null;

    final scenes = <Scene>[];
    for (final node in raw) {
      final scene = Scene.tryParse(node, index: scenes.length);
      if (scene != null) scenes.add(scene);
    }
    if (scenes.isEmpty) return null;

    return _Written(narration: narration, scenes: scenes);
  }

  /// The last sentence of a part, handed to the next one so it continues
  /// rather than starting again.
  static String _lastSentence(String narration) {
    final trimmed = narration.trim();
    final matches = RegExp(r'[^.!?]+[.!?]').allMatches(trimmed).toList();
    if (matches.isEmpty) return trimmed;
    return trimmed.substring(matches.last.start, matches.last.end).trim();
  }
}

class _Written {
  const _Written({required this.narration, required this.scenes});

  final String narration;
  final List<Scene> scenes;
}
