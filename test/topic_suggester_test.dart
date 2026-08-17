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

TopicHistory _history(List<String> topics) {
  var history = const TopicHistory([]);
  for (final topic in topics) {
    history = history.withRun(
      TopicRun(topic: topic, at: DateTime.now(), titles: ['a title']),
    );
  }
  return history;
}

TopicSuggester _suggester(_StubLlm llm) =>
    TopicSuggester(llm: llm, log: Logger(minLevel: LogLevel.error));

void main() {
  test('returns a subject to write within', () async {
    final llm = _StubLlm({
      'topic': 'How everyday tools got their shapes',
      'reason': 'Tools are filmed constantly.',
    });

    final topic = await _suggester(llm).suggest(
      history: const TopicHistory([]),
      audience: 'viewers in the United States',
    );

    expect(topic, 'How everyday tools got their shapes');
  });

  test('is told what has already been covered', () async {
    // Without this the same subject comes back worded differently, which the
    // title de-duplication does not catch — and nothing reports it.
    final llm = _StubLlm({'topic': 'Something new', 'reason': 'r'});

    await _suggester(llm).suggest(
      history: _history(['Car parts that fail', 'Word origins']),
      audience: 'viewers in the United States',
    );

    expect(llm.seen!.prompt, contains('Car parts that fail'));
    expect(llm.seen!.prompt, contains('Word origins'));
  });

  test('refuses a subject that repeats one already covered', () async {
    // The check exists because being told not to repeat is not the same as
    // not repeating.
    final llm = _StubLlm({'topic': 'word origins', 'reason': 'r'});

    final topic = await _suggester(llm).suggest(
      history: _history(['Word Origins']),
      audience: 'viewers in the United States',
    );

    expect(topic, isNull);
  });

  group('when no subject can be had', () {
    test('a failing model yields null rather than a guess', () async {
      // The caller asks the operator instead. A batch built on a guessed
      // subject costs real money to find out about.
      final llm = _StubLlm(const {}, failure: PermanentFailure('no credit'));

      expect(
        await _suggester(llm).suggest(
          history: const TopicHistory([]),
          audience: 'a',
        ),
        isNull,
      );
    });

    test('an empty answer yields null', () async {
      final llm = _StubLlm({'topic': '  ', 'reason': ''});

      expect(
        await _suggester(llm).suggest(
          history: const TopicHistory([]),
          audience: 'a',
        ),
        isNull,
      );
    });
  });

  group('the instructions', () {
    test('name the constraint that actually decides a subject', () {
      // Every failed batch so far failed because stock could not show the
      // subject, not because the subject was uninteresting.
      expect(TopicSuggester.systemPrompt, contains('stock footage libraries'));
      expect(TopicSuggester.systemPrompt, contains('historical'));
    });

    test('ask for a direction, not a single video', () {
      expect(TopicSuggester.systemPrompt, contains('ten separate videos'));
    });

    test('forbid the list of examples that causes the repetition', () {
      // A real batch: "retail fixtures, such as trolleys, scanners, freezer
      // doors and turnstiles" produced three trolley videos and two about
      // scanners, because the writer took the list as the assignment.
      expect(TopicSuggester.systemPrompt, contains('Do not list examples'));
      expect(TopicSuggester.systemPrompt, contains('takes the list as the'));
    });

    test('require breadth, not one room', () {
      expect(TopicSuggester.systemPrompt, contains('one room'));
      expect(TopicSuggester.systemPrompt, contains('need share an object'));
    });
  });

  test('the schema stays inside the API subset', () {
    final schema = TopicSuggester.schema();

    expect(schema['additionalProperties'], isFalse);
    expect(schema['required'], ['topic', 'reason']);
    expect(schema.toString(), isNot(contains('minLength')));
  });
}
