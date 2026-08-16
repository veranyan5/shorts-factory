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

Scene _scene() => Scene(
      index: 2,
      text: 'A bulge means the steel belts inside have snapped.',
      description: 'A cutaway of a tyre showing the belts.',
      footageType: 'stock',
      searchQueries: const [
        'tire cross section animation',
        'steel belts tire diagram',
      ],
    );

QueryRewriter _rewriter(_StubLlm llm) =>
    QueryRewriter(llm: llm, log: Logger(minLevel: LogLevel.error));

void main() {
  test('returns the fresh phrases', () async {
    final llm = _StubLlm({
      'queries': ['mechanic inspecting tyre', 'tyre sidewall close up'],
    });

    final queries = await _rewriter(llm).rewrite(
      scene: _scene(),
      reason: 'The model rejected every candidate.',
    );

    expect(queries, ['mechanic inspecting tyre', 'tyre sidewall close up']);
  });

  test('drops anything already tried', () async {
    // The caller has searched those; handing them back spends the budget on
    // a repeat.
    final llm = _StubLlm({
      'queries': ['Steel Belts Tire Diagram', 'tyre shop workshop'],
    });

    final queries = await _rewriter(llm).rewrite(
      scene: _scene(),
      reason: 'nothing found',
    );

    expect(queries, ['tyre shop workshop']);
  });

  test('shows the model what failed and why', () async {
    final llm = _StubLlm({'queries': <String>['x']});

    await _rewriter(llm).rewrite(
      scene: _scene(),
      reason: 'The model rejected every candidate.',
    );

    expect(llm.seen!.prompt, contains('steel belts tire diagram'));
    expect(llm.seen!.prompt, contains('rejected every candidate'));
    expect(llm.seen!.prompt, contains('A bulge means'));
  });

  group('when nothing better can be had', () {
    test('an answer of only repeats yields null', () async {
      final llm = _StubLlm({
        'queries': ['tire cross section animation'],
      });

      expect(
        await _rewriter(llm).rewrite(scene: _scene(), reason: 'x'),
        isNull,
      );
    });

    test('an empty answer yields null', () async {
      final llm = _StubLlm({'queries': <String>[]});

      expect(
        await _rewriter(llm).rewrite(scene: _scene(), reason: 'x'),
        isNull,
      );
    });

    test('a failing model yields null rather than the old phrases', () async {
      final llm = _StubLlm(const {}, failure: PermanentFailure('no credit'));

      expect(
        await _rewriter(llm).rewrite(scene: _scene(), reason: 'x'),
        isNull,
      );
    });

    test('a malformed answer yields null', () async {
      final llm = _StubLlm({'queries': 'not a list'});

      expect(
        await _rewriter(llm).rewrite(scene: _scene(), reason: 'x'),
        isNull,
      );
    });
  });

  group('the instructions', () {
    test('name what stock libraries do not hold', () {
      // Every scene that failed this way asked for an illustration of an
      // idea rather than a shot of a thing.
      expect(QueryRewriter.systemPrompt, contains('diagrams'));
      expect(QueryRewriter.systemPrompt, contains('nobody stages that'));
    });

    test('say to move outward rather than restate', () {
      expect(QueryRewriter.systemPrompt, contains('Move outward'));
      expect(QueryRewriter.systemPrompt, contains('common name'));
    });
  });
}
