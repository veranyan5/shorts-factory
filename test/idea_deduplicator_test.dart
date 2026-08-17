import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

class _StubLlm implements LlmProvider {
  _StubLlm(this.answer, {this.failure});

  final Map<String, dynamic> answer;
  final Object? failure;
  LlmRequest? seen;

  @override
  String get id => 'stub';
  @override
  String get displayName => 'Stub';
  @override
  bool get isPaid => false;
  @override
  Future<void> ensureReady() async {}
  @override
  void close() {}

  @override
  Future<LlmResult> generateJson(LlmRequest request) async {
    seen = request;
    if (failure != null) throw failure!;
    return LlmResult(json: answer, usage: const LlmUsage());
  }
}

Idea _idea(int id, String title) => Idea(
      id: id,
      title: title,
      hook: 'A hook for $title.',
      concept: 'A concept.',
      viralScore: 80,
      curiosityScore: 80,
      shareabilityScore: 80,
      visualPotential: 80,
    );

Map<String, dynamic> _drops(List<(int, int)> pairs) => {
      'duplicates': [
        for (final (drop, repeats) in pairs)
          {'drop_id': drop, 'repeats_id': repeats, 'reason': 'same video'},
      ],
    };

IdeaDeduplicator _dedup(_StubLlm llm) =>
    IdeaDeduplicator(llm: llm, log: Logger(minLevel: LogLevel.error));

void main() {
  final batch = [
    _idea(1, 'The Traffic Button Sensor'),
    _idea(2, 'Manhole Shape'),
    _idea(3, 'Crosswalk Button Deception'),
  ];

  test('drops the idea the model names', () async {
    // The case word overlap cannot reach: same subject, different vocabulary.
    final llm = _StubLlm(_drops([(3, 1)]));
    final kept = await _dedup(llm).deduplicate(batch);

    expect(kept.map((i) => i.id), [1, 2]);
  });

  test('keeps everything when nothing repeats', () async {
    final llm = _StubLlm(_drops(const []));
    final kept = await _dedup(llm).deduplicate(batch);

    expect(kept, hasLength(3));
  });

  test('shows the model each idea with its hook', () async {
    final llm = _StubLlm(_drops(const []));
    await _dedup(llm).deduplicate(batch);

    expect(llm.seen!.prompt, contains('The Traffic Button Sensor'));
    expect(llm.seen!.prompt, contains('A hook for Manhole Shape.'));
  });

  group('refusing to be talked out of a batch', () {
    test('an answer that drops most of the batch is ignored', () async {
      // A model that decides everything repeats would empty the batch, and
      // losing the batch is worse than a repeat inside it.
      final llm = _StubLlm(_drops([(1, 2), (3, 2)]));
      final kept = await _dedup(llm).deduplicate(batch);

      expect(kept, hasLength(3));
    });

    test('an id that does not exist is ignored', () async {
      final llm = _StubLlm(_drops([(99, 1)]));
      final kept = await _dedup(llm).deduplicate(batch);

      expect(kept, hasLength(3));
    });

    test('a failing model leaves the ideas alone', () async {
      // This runs after the ideas are paid for.
      final llm = _StubLlm(const {}, failure: PermanentFailure('no credit'));
      final kept = await _dedup(llm).deduplicate(batch);

      expect(kept, hasLength(3));
    });

    test('a malformed answer leaves the ideas alone', () async {
      final llm = _StubLlm({'duplicates': 'not a list'});
      final kept = await _dedup(llm).deduplicate(batch);

      expect(kept, hasLength(3));
    });
  });

  test('a single idea is returned without asking', () async {
    final llm = _StubLlm(_drops(const []));
    final kept = await _dedup(llm).deduplicate([_idea(1, 'Alone')]);

    expect(kept, hasLength(1));
    expect(llm.seen, isNull, reason: 'nothing to compare it against');
  });

  group('the instructions', () {
    test('say what makes two ideas the same video', () {
      expect(IdeaDeduplicator.systemPrompt, contains('learn nothing new'));
    });

    test('warn against treating a shared subject as a repeat', () {
      // Otherwise a batch on one topic collapses to a single video.
      expect(IdeaDeduplicator.systemPrompt, contains('shared subject alone'));
      expect(IdeaDeduplicator.systemPrompt, contains('different points'));
    });

    test('catch two ideas that contradict each other', () {
      // A real batch carried both "your door sags because the pins wear out"
      // and "your door is not sagging, the hinges have adjustment screws".
      // Published together they make the channel look like it does not know.
      expect(IdeaDeduplicator.systemPrompt, contains('contradicts another'));
      expect(IdeaDeduplicator.systemPrompt, contains('look like it does not'));
    });

    test('cap how many videos one thing gets in a batch', () {
      // Three of nine were about hinges. Nothing repeated exactly; the batch
      // was still about hinges.
      expect(IdeaDeduplicator.systemPrompt, contains('third about one thing'));
      expect(IdeaDeduplicator.systemPrompt, contains('channel about hinges'));
    });
  });

  test('the schema stays inside the API subset', () {
    final schema = IdeaDeduplicator.schema().toString();

    expect(schema, isNot(contains('minItems')));
    expect(schema, contains('additionalProperties'));
  });
}
