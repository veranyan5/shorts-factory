import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

void main() {
  test('returns ideas for an ideas schema', () async {
    final result = await MockProvider().generateJson(LlmRequest(
      system: 's',
      prompt: 'Generate exactly 7 short-form video ideas',
      jsonSchema: IdeaPrompts.schema(),
      maxTokens: 1000,
    ));

    expect(result.json['ideas'], isA<List<dynamic>>());
    expect((result.json['ideas'] as List).length, 7);
  });

  test('returns a script for a script schema', () async {
    final result = await MockProvider().generateJson(LlmRequest(
      system: 's',
      prompt: 'Write the narration for a 25 second video, then split it into '
          'between 3 and 6 visual scenes.',
      jsonSchema: ScriptPrompts.schema(),
      maxTokens: 1000,
    ));

    expect(result.json['narration'], isA<String>());
    expect(result.json['scenes'], isA<List<dynamic>>());
  });

  test('mock scripts reconstruct their own narration exactly', () async {
    final result = await MockProvider().generateJson(LlmRequest(
      system: 's',
      prompt: 'between 3 and 6 visual scenes',
      jsonSchema: ScriptPrompts.schema(),
      maxTokens: 1000,
    ));

    final narration = result.json['narration'] as String;
    final scenes = (result.json['scenes'] as List)
        .cast<Map<String, dynamic>>()
        .map((scene) => scene['text'] as String)
        .join(' ');

    expect(
      ScriptValidator.normalizeWhitespace(scenes),
      ScriptValidator.normalizeWhitespace(narration),
    );
  });

  test('mock scenes carry a valid footage type and queries', () async {
    final result = await MockProvider().generateJson(LlmRequest(
      system: 's',
      prompt: 'between 3 and 6 visual scenes',
      jsonSchema: ScriptPrompts.schema(),
      maxTokens: 1000,
    ));

    for (final raw in result.json['scenes'] as List) {
      final scene = raw as Map<String, dynamic>;
      expect(Scene.footageTypes, contains(scene['footage_type']));
      expect((scene['search_queries'] as List).length, inInclusiveRange(2, 5));
    }
  });
}
