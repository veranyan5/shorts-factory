import 'dart:math';

import '../models/script.dart';
import 'llm_provider.dart';

/// Offline fake backend. Costs nothing, needs no network, and lets you exercise
/// the whole pipeline — batching, retries, dedup, scoring, file output —
/// before spending a cent on a real API.
///
/// It reads the requested item count out of the prompt ("Generate exactly N")
/// rather than guessing, so batching behaves exactly as it would for real.
class MockProvider implements LlmProvider {
  MockProvider({int seed = 42}) : _random = Random(seed);

  final Random _random;
  int _counter = 0;

  static const _subjects = [
    'gravity',
    'deep water',
    'ancient bones',
    'volcanic ash',
    'radio silence',
    'frozen soil',
    'desert wind',
  ];

  static const _angles = [
    'breaks the usual rule',
    'hides a second answer',
    'reverses overnight',
    'was measured wrong',
    'behaves like a liquid',
  ];

  @override
  String get id => 'mock';

  @override
  String get displayName => 'Mock (offline test data)';

  @override
  bool get isPaid => false;

  @override
  Future<void> ensureReady() async {}

  @override
  Future<LlmResult> generateJson(LlmRequest request) async {
    // Simulate a little latency so progress output looks realistic.
    await Future<void>.delayed(const Duration(milliseconds: 120));

    final properties =
        request.jsonSchema['properties'] as Map<String, dynamic>? ?? const {};

    final json = properties.containsKey('scenes')
        ? _script(request.prompt)
        : _ideas(request.prompt);

    return LlmResult(json: json, usage: const LlmUsage());
  }

  Map<String, dynamic> _ideas(String prompt) {
    final match = RegExp(r'Generate exactly (\d+)').firstMatch(prompt);
    final count = int.tryParse(match?.group(1) ?? '') ?? 10;

    final ideas = List.generate(count, (_) {
      _counter++;
      // Vary the wording so de-duplication has something realistic to chew on:
      // identical placeholders would collapse into a single surviving idea.
      final subject = _subjects[_counter % _subjects.length];
      final angle = _angles[(_counter ~/ _subjects.length) % _angles.length];
      return {
        'title': 'Mock $_counter: $subject $angle',
        'hook': 'Nobody expects what happens when $subject $angle.',
        'concept': 'Placeholder concept #$_counter about $subject, generated '
            'offline by MockProvider so the pipeline can be tested without '
            'an API key.',
        'estimated_viral_score': 50 + _random.nextInt(50),
        'curiosity_score': 50 + _random.nextInt(50),
        'shareability_score': 40 + _random.nextInt(60),
        'visual_potential': 40 + _random.nextInt(60),
      };
    });

    return {'ideas': ideas};
  }

  /// Builds narration from whole sentences, then hands each sentence to a
  /// scene — so the mock satisfies the same coverage invariant the validator
  /// enforces on real output.
  Map<String, dynamic> _script(String prompt) {
    _counter++;
    final subject = _subjects[_counter % _subjects.length];

    final sentences = [
      'Something about $subject is not what it appears to be.',
      'For years the obvious explanation went unquestioned.',
      'Then a closer look showed the opposite was true.',
      'That is why $subject still surprises people today.',
    ];

    final scenes = <Map<String, dynamic>>[];
    for (var i = 0; i < sentences.length; i++) {
      scenes.add({
        'text': sentences[i],
        'description': 'Placeholder visual $i showing $subject',
        'footage_type': Scene.footageTypes[i % Scene.footageTypes.length],
        'search_queries': ['$subject closeup', '$subject wide shot'],
      });
    }

    return {'narration': sentences.join(' '), 'scenes': scenes};
  }

  @override
  void close() {}
}
