import '../core/logger.dart';
import '../core/retry.dart';
import '../models/script.dart';
import 'clip_scorer.dart';
import 'clip_selector.dart';
import 'pexels_client.dart';
import 'pixabay_client.dart';

/// Finds the clip that should illustrate a scene.
///
/// Separate from rendering on purpose: a batch can be checked for footage
/// before a minute of encoding is spent on it, and the check and the render
/// then agree on the same clip instead of each searching for itself.
/// What the search settled on for one scene.
class FootageFind {
  const FootageFind({required this.clip, required this.modelRejected});

  const FootageFind.none()
      : clip = null,
        modelRejected = false;

  /// The clip to show, or null when nothing at all was found.
  final ScoredClip? clip;

  /// The model looked at every candidate and said none illustrates the line.
  ///
  /// Something is still shown — a black screen is worse — but this is the
  /// honest signal that a scene cannot be illustrated, and it is what makes a
  /// script worth dropping before it is rendered.
  final bool modelRejected;
}

class FootageScout {
  FootageScout({
    required this.pexels,
    required this.log,
    this.pixabay,
    this.selector,
  });

  final PexelsClient pexels;
  final Logger log;

  /// A second library, searched alongside Pexels.
  final PixabayClient? pixabay;

  /// When set, the model re-ranks the shortlist instead of trusting word
  /// overlap alone.
  final LlmClipSelector? selector;

  /// Searches, scores and picks the clip for [scene] without downloading it.
  ///
  /// Separated from fetching so the batch can be checked for footage before a
  /// minute of rendering is spent on it — and so that check and render agree
  /// on the same clip instead of searching twice.
  Future<FootageFind> find(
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

    if (candidates.isEmpty) return const FootageFind.none();
    candidates.sort((a, b) => b.score.compareTo(a.score));

    final chooser = selector;
    final chosen = chooser == null
        ? candidates.first
        : await chooser.choose(scene: scene, candidates: candidates);

    if (chosen == null) {
      log.warn('Scene ${scene.index}: nothing suitable found among '
          '${candidates.length} candidates.');
      return const FootageFind.none();
    }

    // The selector hands back the top-scored clip when it rejects them all,
    // so a rejection is recognised by that identity rather than by a null.
    final rejected = chooser != null && identical(chosen, candidates.first) &&
        chooser.lastRejectedAll;

    final best = chosen;
    if (chooser == null && !best.isRelevant) {
      // Better a loosely related shot than a black frame, but say so — this
      // is the scene a human would want to replace by hand.
      log.warn('Scene ${scene.index}: no clearly matching footage '
          '(best "${best.clip.slug}" scored '
          '${best.score.toStringAsFixed(2)}).');
    }

    log.debug('Scene ${scene.index}: "${best.query}" -> ${best.clip.slug} '
        '(score ${best.score.toStringAsFixed(2)}, '
        '${best.clip.durationSeconds}s)');
    return FootageFind(clip: best, modelRejected: rejected);
  }
}
