import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// Returns one canned reply, or throws the given failure.
class _FakeProvider implements LlmProvider {
  _FakeProvider({this.reply, this.failure});

  final Map<String, dynamic>? reply;
  final Object? failure;
  final List<String> prompts = [];

  @override
  String get id => 'fake';

  @override
  String get displayName => 'Fake';

  @override
  bool get isPaid => false;

  @override
  Future<void> ensureReady() async {}

  @override
  Future<LlmResult> generateJson(LlmRequest request) async {
    prompts.add(request.prompt);
    final thrown = failure;
    if (thrown != null) throw thrown;
    return LlmResult(json: reply!, usage: const LlmUsage(outputTokens: 5));
  }

  @override
  void close() {}
}

ScoredClip _candidate(String slug, {double score = 0.5}) => ScoredClip(
      clip: StockClip(
        id: slug.hashCode,
        url: 'https://example.com/$slug.mp4',
        pageUrl: 'https://www.pexels.com/video/$slug-1/',
        width: 1080,
        height: 1920,
        durationSeconds: 15,
      ),
      query: 'hands weaving vines',
      score: score,
    );

Scene _scene() => Scene(
      index: 2,
      text: 'They train them by hand, year after year.',
      description: 'villagers guiding tree roots across a river',
      footageType: 'people',
      searchQueries: const ['hands weaving vines'],
    );

LlmClipSelector _selector(_FakeProvider provider) => LlmClipSelector(
      llm: provider,
      log: Logger(minLevel: LogLevel.error, useColor: false),
      maxTokens: 500,
    );

void main() {
  final loom = _candidate('a-person-weaving-using-a-hand-loom', score: 0.9);
  final roots = _candidate('hands-tying-tree-roots-over-river', score: 0.4);

  test('takes the model choice over the higher word-overlap score', () {
    // The loom scores higher on words; the model is asked because words are
    // exactly what gets this wrong.
    final provider = _FakeProvider(reply: {'choice': 1, 'reason': 'shows it'});

    expect(
      _selector(provider).choose(scene: _scene(), candidates: [loom, roots]),
      completion(same(roots)),
    );
  });

  test('still returns a clip when the model rejects every candidate', () {
    // The model is asked to name the best clip, and it is entitled to think
    // none of them is good. But the caller renders a black screen when it
    // gets nothing back, and a loosely related shot beats a black screen in
    // a video someone is about to publish. Every other failure path here
    // already falls back; a deliberate rejection must not be the one case
    // that ends up worse than a crash.
    final provider =
        _FakeProvider(reply: {'choice': -1, 'reason': 'all unrelated'});

    expect(
      _selector(provider).choose(scene: _scene(), candidates: [loom, roots]),
      completion(same(loom)),
    );
  });

  test('returns nothing only when there was nothing to choose between', () {
    // The one honest reason for a black frame: no candidate existed at all.
    final provider = _FakeProvider(reply: {'choice': 0, 'reason': 'x'});

    expect(
      _selector(provider).choose(scene: _scene(), candidates: const []),
      completion(isNull),
    );
  });

  test('falls back to the top-scored clip when the choice is out of range', () {
    final provider = _FakeProvider(reply: {'choice': 99, 'reason': 'oops'});

    expect(
      _selector(provider).choose(scene: _scene(), candidates: [loom, roots]),
      completion(same(loom)),
    );
  });

  test('falls back to the top-scored clip when the call fails', () {
    final provider = _FakeProvider(failure: PermanentFailure('no key'));

    expect(
      _selector(provider).choose(scene: _scene(), candidates: [loom, roots]),
      completion(same(loom)),
    );
  });

  test('does not call the model when there is nothing to choose between',
      () async {
    final provider = _FakeProvider(reply: {'choice': 0, 'reason': 'x'});

    final chosen = await _selector(provider)
        .choose(scene: _scene(), candidates: [loom]);

    expect(chosen, same(loom));
    expect(provider.prompts, isEmpty);
  });

  test('returns null for an empty candidate list', () {
    final provider = _FakeProvider(reply: {'choice': 0, 'reason': 'x'});

    expect(
      _selector(provider).choose(scene: _scene(), candidates: []),
      completion(isNull),
    );
  });

  test('shows the model the narration and every candidate', () async {
    final provider = _FakeProvider(reply: {'choice': 0, 'reason': 'x'});

    await _selector(provider)
        .choose(scene: _scene(), candidates: [loom, roots]);

    final prompt = provider.prompts.single;
    expect(prompt, contains('They train them by hand'));
    expect(prompt, contains('villagers guiding tree roots'));
    expect(prompt, contains('person weaving using a hand loom'));
    expect(prompt, contains('hands tying tree roots over river'));
  });

  test('accumulates usage so the run can report what choosing cost', () async {
    final provider = _FakeProvider(reply: {'choice': 0, 'reason': 'x'});
    final selector = _selector(provider);

    await selector.choose(scene: _scene(), candidates: [loom, roots]);
    await selector.choose(scene: _scene(), candidates: [loom, roots]);

    expect(selector.usage.outputTokens, 10);
  });

  test('schema is closed and asks for both fields', () {
    final schema = LlmClipSelector.schema();

    expect(schema['additionalProperties'], isFalse);
    expect(schema['required'], containsAll(['choice', 'reason']));
  });
}
