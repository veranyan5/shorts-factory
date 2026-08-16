import '../core/logger.dart';
import '../core/retry.dart';
import '../llm/llm_provider.dart';
import '../models/script.dart';
import 'clip_scorer.dart';

/// Picks which stock clip actually fits a scene, by asking the model.
///
/// Word overlap between a query and a clip's description gets you most of the
/// way, but it cannot tell "weaving textile on a loom" from "weaving vines in
/// a jungle" — the words match, the meaning does not. The model reads the
/// narration and the candidate descriptions together and answers the question
/// overlap can't: does this footage show what the line is talking about?
///
/// [ClipScorer] still runs first and narrows the field, so the request stays
/// small and cheap. This is a re-rank of a shortlist, not a search.
class LlmClipSelector {
  LlmClipSelector({
    required this.llm,
    required this.log,
    required this.maxTokens,
    this.shortlistSize = 12,
  });

  final LlmProvider llm;
  final Logger log;
  final int maxTokens;

  /// How many candidates the model is asked to choose between.
  final int shortlistSize;

  /// Tokens spent choosing footage, so the cost shows up in the run summary.
  LlmUsage usage = const LlmUsage();

  /// Whether the last call rejected every candidate.
  ///
  /// A rejection still returns a clip, because a black screen is worse than a
  /// loose match — but the caller needs to know it happened to judge whether
  /// the script is worth rendering at all.
  bool lastRejectedAll = false;

  /// Returns the chosen clip, or null when the model rejects every candidate.
  ///
  /// Any failure falls back to [candidates] order, which is already sorted by
  /// word overlap — a worse pick is better than no video.
  Future<ScoredClip?> choose({
    required Scene scene,
    required List<ScoredClip> candidates,
  }) async {
    if (candidates.isEmpty) return null;
    if (candidates.length == 1) return candidates.first;

    final shortlist = candidates.take(shortlistSize).toList();

    final LlmResult result;
    try {
      result = await withRetry(
        () => llm.generateJson(LlmRequest(
          system: _system,
          prompt: _promptFor(scene, shortlist),
          jsonSchema: schema(),
          maxTokens: maxTokens,
        )),
        maxAttempts: 2,
        log: log,
        label: 'footage choice for scene ${scene.index}',
      );
    } on PermanentFailure catch (e) {
      log.warn('Scene ${scene.index}: footage choice failed (${e.message}), '
          'falling back to the highest word-overlap clip.');
      return shortlist.first;
    }

    usage = usage + result.usage;

    lastRejectedAll = false;
    final choice = (result.json['choice'] as num?)?.toInt();
    final reason = result.json['reason']?.toString() ?? '';

    if (choice == null || choice < 0) {
      // The model is entitled to think none of the clips is good, but the
      // caller answers an empty hand with a black screen — and a loosely
      // related shot beats a black screen in a video about to be published.
      // Every other failure path below already falls back; a deliberate
      // rejection must not be the one case that ends up worse than a crash.
      log.warn('Scene ${scene.index}: model found nothing that fits '
          '($reason) — using the highest word-overlap clip instead.');
      lastRejectedAll = true;
      return shortlist.first;
    }
    if (choice >= shortlist.length) {
      log.warn('Scene ${scene.index}: model chose $choice, out of range — '
          'falling back to the highest word-overlap clip.');
      return shortlist.first;
    }

    log.debug('Scene ${scene.index}: model chose #$choice — $reason');
    return shortlist[choice];
  }

  static const _system = '''
You choose stock footage for one scene of a narrated short video.

You are given the line the narrator speaks, what the scene should show, and
a numbered list of available clips. Each clip is described by the words in
its filename — that is all the information the stock library provides.

Choose the clip a viewer would accept as illustrating that line. Judge by
what is actually in the footage, not by shared words: a clip about weaving
textile does not illustrate weaving plants, and a clip of a city river does
not illustrate a jungle river.

Some candidates are photographs rather than video. A photograph is shown with
a slow camera move across it, so it is a real option — prefer a photograph of
the right subject over a video of the wrong one, and a video over a
photograph when both show the subject.

Prefer literal depictions of the subject. Where nothing literal exists, an
atmospheric shot of the right place, material or mood is acceptable. A clip
that would confuse or mislead the viewer is not — if every option is like
that, say so instead of choosing one.''';

  String _promptFor(Scene scene, List<ScoredClip> shortlist) {
    final buffer = StringBuffer()
      ..writeln('Narration for this scene:')
      ..writeln('  "${scene.text}"')
      ..writeln()
      ..writeln('What the scene should show:')
      ..writeln('  ${scene.description}')
      ..writeln('  (footage type: ${scene.footageType})')
      ..writeln()
      ..writeln('Available clips:');

    for (var i = 0; i < shortlist.length; i++) {
      final clip = shortlist[i].clip;
      buffer.writeln('  $i: ${clip.slug.replaceAll("-", " ")} '
          '(${clip.isStill ? "photo" : "${clip.durationSeconds}s video"})');
    }

    buffer
      ..writeln()
      ..writeln('Answer with the number of the best clip, or -1 if none of '
          'them would make sense over this line.');

    return buffer.toString();
  }

  /// Response schema. `choice` is a plain integer because the API's schema
  /// subset has no way to express "an index into this list"; the range is
  /// checked in Dart.
  static Map<String, dynamic> schema() => {
        'type': 'object',
        'properties': {
          'choice': {'type': 'integer'},
          'reason': {'type': 'string'},
        },
        'required': ['choice', 'reason'],
        'additionalProperties': false,
      };
}
