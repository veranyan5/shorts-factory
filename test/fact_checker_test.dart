import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// A checker backend under the test's control.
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

Script _script() => Script(
      id: 1,
      ideaId: 1,
      title: 'Why toasters look the way they do',
      narration: 'Toasters pop to the left. Nobody knows why.',
      scenes: [
        Scene(
          index: 1,
          text: 'Toasters pop to the left.',
          description: 'A toaster on a kitchen counter.',
          footageType: 'stock',
          searchQueries: const ['toaster kitchen'],
        ),
        Scene(
          index: 2,
          text: 'Nobody knows why.',
          description: 'Someone shrugging.',
          footageType: 'stock',
          searchQueries: const ['person shrugging'],
        ),
      ],
    );

Map<String, dynamic> _answer(List<Map<String, String>> claims) => {
      'claims': claims,
    };

void main() {
  late Logger log;
  setUp(() => log = Logger(minLevel: LogLevel.error));

  test('turns the checker answer into verdicts', () async {
    final llm = _StubLlm(_answer([
      {
        'claim': 'Toasters pop to the left.',
        'status': 'contradicted',
        'reason': 'Toasters eject upward.',
      },
    ]));

    final report = await FactChecker(llm: llm, log: log).check(_script());

    expect(report.scriptId, 1);
    expect(report.needsRewrite, isTrue);
    expect(report.verdicts.single.reason, 'Toasters eject upward.');
  });

  test('shows the checker the narration it has to judge', () async {
    final llm = _StubLlm(_answer([]));
    await FactChecker(llm: llm, log: log).check(_script());

    expect(llm.seen!.prompt, contains('Toasters pop to the left.'));
  });

  test('does not show the checker the title it is meant to doubt', () async {
    // The title states the premise as fact. Feeding it in invites the checker
    // to accept the premise and only judge the wording around it.
    final llm = _StubLlm(_answer([]));
    await FactChecker(llm: llm, log: log).check(_script());

    expect(llm.seen!.prompt, isNot(contains('Why toasters look the way')));
  });

  group('when the check cannot be trusted', () {
    test('an empty answer is not a pass', () async {
      final llm = _StubLlm(_answer([]));
      final report = await FactChecker(llm: llm, log: log).check(_script());

      expect(report.checked, isFalse);
      expect(report.isClean, isFalse);
    });

    test('a failing checker never blocks production', () async {
      // Fact checking is a safety net, not a gate. If the checker is down,
      // the batch still has to be producible.
      final llm = _StubLlm(const {}, failure: PermanentFailure('no credit'));
      final report = await FactChecker(llm: llm, log: log).check(_script());

      expect(report.checked, isFalse);
      expect(report.needsRewrite, isFalse);
    });

    test('a malformed claim list does not crash the run', () async {
      final llm = _StubLlm({'claims': 'not a list'});
      final report = await FactChecker(llm: llm, log: log).check(_script());

      expect(report.checked, isFalse);
    });
  });

  group('the schema stays inside the API subset', () {
    final schema = FactCheckPrompts.schema();

    test('every object forbids extra properties', () {
      void walk(Map<String, dynamic> node) {
        if (node['type'] == 'object') {
          expect(node['additionalProperties'], isFalse,
              reason: 'objects must forbid extra properties');
          expect(node['required'], isNotNull);
        }
        for (final value in node.values) {
          if (value is Map<String, dynamic>) walk(value);
        }
      }

      walk(schema);
    });

    test('no length or range keywords, which the API rejects', () {
      final text = schema.toString();
      for (final banned in ['minItems', 'maxItems', 'minLength', 'maximum']) {
        expect(text, isNot(contains(banned)));
      }
    });
  });
}
