import '../core/logger.dart';
import '../core/retry.dart';
import '../llm/llm_provider.dart';
import '../models/script.dart';

/// Asks for different search phrases when a scene found nothing.
///
/// A script whose scenes cannot be illustrated is dropped, and its narration
/// has already been written and paid for. Often the subject is filmable and
/// the phrasing was not: "steel belts tyre diagram" returns nothing anywhere,
/// while "mechanic inspecting tyre" returns thousands. That is worth one
/// small call before giving the script up.
class QueryRewriter {
  QueryRewriter({
    required this.llm,
    required this.log,
    this.maxTokens = 1000,
  });

  final LlmProvider llm;
  final Logger log;
  final int maxTokens;

  /// Returns fresh queries for [scene], or null when none can be had.
  ///
  /// Null rather than the old ones: the caller has already tried those, and
  /// handing them back would spend the search budget on a repeat.
  Future<List<String>?> rewrite({
    required Scene scene,
    required String reason,
  }) async {
    final LlmResult result;
    try {
      result = await withRetry(
        () => llm.generateJson(LlmRequest(
          system: systemPrompt,
          prompt: promptFor(scene: scene, reason: reason),
          jsonSchema: schema(),
          maxTokens: maxTokens,
        )),
        maxAttempts: 2,
        log: log,
        label: 'new queries for scene ${scene.index}',
      );
    } on PermanentFailure catch (e) {
      log.warn('Could not think of other search phrases: ${e.message}');
      return null;
    }

    final raw = result.json['queries'];
    if (raw is! List) return null;

    final tried = scene.searchQueries.map((q) => q.toLowerCase()).toSet();
    final fresh = [
      for (final node in raw)
        if (node.toString().trim() case final query when query.isNotEmpty)
          if (!tried.contains(query.toLowerCase())) query,
    ];

    return fresh.isEmpty ? null : fresh;
  }

  static const systemPrompt = '''
A scene in a short video needs stock footage, and the phrases it was searched
with returned nothing usable. Write different ones.

The subject is usually findable and the phrasing was not. Stock libraries hold
ordinary life filmed plainly: objects, hands, tools, streets, workshops,
machines, weather. They hold no diagrams, cross-sections, cutaways,
animations, thermal views or captioned illustrations, and almost nothing of
the moment something breaks — nobody stages that.

So do not restate the failed phrase. Move outward: name the object by its
common name rather than its technical one, name the place it lives in, name a
person handling it, name the material it is made of. "Mechanic inspecting
tyre" instead of "steel belts tyre diagram". "Brake disc close up" instead of
"infrared brake temperature". A real shot of the surrounding subject
illustrates the line; an imagined shot of the exact one leaves it empty.

Two to four phrases, at most six words each, each aiming somewhere different.
Phrases that merely reword one another waste the attempt.''';

  static String promptFor({required Scene scene, required String reason}) => '''
The narrator says:
  "${scene.text}"

The scene should show:
  ${scene.description}

These were searched and came back with nothing usable:
${scene.searchQueries.map((q) => '  - $q').join('\n')}

$reason

Write different search phrases for this scene.''';

  /// Response schema, inside the API's supported subset.
  static Map<String, dynamic> schema() => {
        'type': 'object',
        'additionalProperties': false,
        'required': ['queries'],
        'properties': {
          'queries': {
            'type': 'array',
            'items': {'type': 'string'},
          },
        },
      };
}
