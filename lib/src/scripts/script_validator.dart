import '../config/app_config.dart';
import '../models/script.dart';

/// Checks a generated script against the rules that later stages depend on.
///
/// Returns every problem it finds rather than the first, so a corrective
/// retry can address all of them in one go.
class ScriptValidator {
  ScriptValidator({required this.scripts, required this.video});

  final ScriptsConfig scripts;
  final VideoConfig video;

  /// Stock libraries match poorly on long phrases.
  static const maxQueryWords = 8;

  List<String> validate(Script script) {
    final problems = <String>[];

    if (script.narration.trim().isEmpty) {
      problems.add('narration is empty');
      return problems; // Nothing else can be meaningfully checked.
    }

    _checkCoverage(script, problems);
    _checkCallToAction(script, problems);
    _checkSceneCount(script, problems);
    _checkScenes(script, problems);
    _checkDuration(script, problems);
    _checkOpener(script, problems);

    return problems;
  }

  /// The load-bearing rule: the words a scene claims to cover must be the
  /// words the voice will actually read.
  /// The narration has to end by asking for something.
  ///
  /// Checked rather than merely requested: a closing question is the one line
  /// the model drops first when it is running out of room, and its absence is
  /// invisible until the video is watched.
  void _checkCallToAction(Script script, List<String> problems) {
    if (!scripts.callToAction) return;

    final narration = script.narration.trimRight();
    if (narration.isEmpty) return;

    // A question mark is the shape a request for a reply takes. Asking for
    // the words "comment" or "tell me" instead would make every script end
    // the same way, which is exactly what makes a call to action ignorable.
    if (!narration.endsWith('?')) {
      problems.add('the narration does not end by asking the viewer '
          'anything — close with a short question about what this video '
          'showed, so there is something to answer in the comments');
    }
  }

  void _checkCoverage(Script script, List<String> problems) {
    final joined =
        normalizeWhitespace(script.scenes.map((s) => s.text).join(' '));
    final expected = normalizeWhitespace(script.narration);

    if (joined != expected) {
      problems.add(
        'scene text does not reconstruct the narration exactly — '
        'scenes must split the narration verbatim, without rewording, '
        'dropping or repeating any part of it',
      );
    }
  }

  void _checkSceneCount(Script script, List<String> problems) {
    final count = script.scenes.length;
    if (count < scripts.minScenes || count > scripts.maxScenes) {
      problems.add(
        'scene count is $count, expected between ${scripts.minScenes} '
        'and ${scripts.maxScenes}',
      );
    }
  }

  void _checkScenes(Script script, List<String> problems) {
    for (final scene in script.scenes) {
      if (scene.description.trim().isEmpty) {
        problems.add('scene ${scene.index} has an empty description');
      }

      final queries =
          scene.searchQueries.where((query) => query.trim().isNotEmpty).toList();

      if (queries.length < scripts.minQueriesPerScene ||
          queries.length > scripts.maxQueriesPerScene) {
        problems.add(
          'scene ${scene.index} has ${queries.length} search queries, '
          'expected between ${scripts.minQueriesPerScene} and '
          '${scripts.maxQueriesPerScene}',
        );
      }

      for (final query in queries) {
        if (Script.wordCount(query) > maxQueryWords) {
          problems.add(
            'scene ${scene.index} has a search query longer than '
            '$maxQueryWords words: "$query"',
          );
        }
      }
    }
  }

  void _checkDuration(Script script, List<String> problems) {
    final limit = video.durationSeconds * scripts.durationTolerance;
    if (script.estimatedSeconds > limit) {
      problems.add(
        'estimated duration is ${script.estimatedSeconds.toStringAsFixed(1)}s, '
        'above the ${limit.toStringAsFixed(1)}s limit for a '
        '${video.durationSeconds}s video — make the narration shorter',
      );
    }
  }

  void _checkOpener(Script script, List<String> problems) {
    final opening = script.narration.trimLeft().toLowerCase();
    for (final banned in scripts.bannedOpeners) {
      if (opening.startsWith(banned)) {
        problems.add('narration opens with the banned phrase "$banned"');
      }
    }
  }

  static String normalizeWhitespace(String text) =>
      text.trim().replaceAll(RegExp(r'\s+'), ' ');
}
