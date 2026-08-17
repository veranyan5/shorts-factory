import 'dart:convert';

import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// Answers every request with the same ideas, keeping what it was asked.
class _FakeProvider implements LlmProvider {
  _FakeProvider(this.reply);

  /// What each request should come back with, as the model would send it.
  final Map<String, dynamic> Function(LlmRequest request) reply;
  final List<LlmRequest> requests = [];

  @override
  String get id => 'fake';
  @override
  String get displayName => 'Fake';
  @override
  bool get isPaid => false;
  @override
  Future<void> ensureReady() async {}
  @override
  void close() {}

  @override
  Future<LlmResult> generateJson(LlmRequest request) async {
    requests.add(request);
    return LlmResult(json: reply(request), usage: const LlmUsage());
  }
}

/// The fields a request was asked to cover, read back off its prompt.
List<String> _fieldsIn(LlmRequest request) =>
    SubjectFields.pool.where(request.prompt.contains).toList();

Map<String, dynamic> _ideas(
  int count, {
  List<String> fields = const [],
  String Function(String)? as,
}) =>
    {
      'ideas': [
        for (var i = 1; i <= count; i++)
          {
            'title': 'Idea $i',
            if (fields.isNotEmpty)
              // Spread over the fields the request asked for, the way a model
              // that followed its instructions would answer.
              'field': (as ?? (f) => f)(fields[(i - 1) % fields.length]),
            'hook': 'A hook for idea $i.',
            'concept': 'A concept.',
            'estimated_viral_score': 70,
            'curiosity_score': 70,
            'shareability_score': 70,
            'visual_potential': 70,
          },
      ],
    };

AppConfig _config({int total = 20, int batchSize = 10}) => AppConfig(
      topic: 'Tigers',
      language: 'English',
      audience: 'viewers in the United States',
      ideas: IdeasConfig(
        numberOfIdeas: total,
        batchSize: batchSize,
        numberOfSelectedIdeas: 10,
        duplicateThreshold: 0.6,
        weights: ScoreWeights(
          viral: 0.30,
          curiosity: 0.30,
          shareability: 0.20,
          visual: 0.20,
        ),
      ),
      video: VideoConfig(durationSeconds: 25, resolution: '1080x1920', fps: 30),
      scripts: ScriptsConfig(
        minScenes: 2,
        maxScenes: 6,
        minQueriesPerScene: 2,
        maxQueriesPerScene: 5,
        wordsPerSecond: 2.6,
        durationTolerance: 1.2,
        bannedOpeners: const [],
        callToAction: false,
      ),
      voice: VoiceConfig(
        provider: 'say',
        elevenlabsVoice: 'rachel',
        elevenlabsModel: 'eleven_multilingual_v2',
        sayVoice: 'Samantha',
        kokoroVoice: 'am_michael',
        kokoroSpeed: 1.0,
      ),
      schedule: ScheduleConfig(enabled: false, slots: const []),
      factCheck: FactCheckConfig(
        enabled: false,
        provider: 'mock',
        claudeModel: 'claude-haiku-4-5',
        ollamaModel: 'gemma3:12b',
        geminiModel: 'gemini-3.1-flash-lite',
      ),
      footage: FootageConfig(
        llmSelection: false,
        clipsPerQuery: 15,
        shortlistSize: 12,
        maxWeakScenes: 1,
        provider: 'mock',
        claudeModel: 'claude-haiku-4-5',
        ollamaModel: 'gemma3:12b',
        geminiModel: 'gemini-3.1-flash-lite',
      ),
      render: RenderConfig(
        motion: true,
        transitionSeconds: 0.4,
        subtitleMarginV: 440,
        subtitleStyle: 'word',
        subtitleFontSize: 96,
        musicEnabled: false,
        musicVolume: 0.12,
      ),
      llm: LlmConfig(
        provider: 'fake',
        claudeModel: 'claude-opus-5',
        ollamaModel: 'llama3.1:8b',
        geminiModel: 'gemini-3.1-flash-lite',
        ollamaHost: 'http://localhost:11434',
        maxTokens: 4000,
        effort: 'low',
      ),
      network: NetworkConfig(
        retryCount: 2,
        timeout: const Duration(seconds: 30),
      ),
    );

IdeaGenerator _generator(
  _FakeProvider provider, {
  List<String> fields = const [],
  AppConfig? config,
}) =>
    IdeaGenerator(
      config: config ?? _config(),
      llm: provider,
      log: Logger(minLevel: LogLevel.error, useColor: false),
      fields: fields,
    );

void main() {
  group('a batch spread across fields', () {
    final fields = SubjectFields.pool.take(4).toList();

    test('every field is asked for by exactly one request', () async {
      // Splitting them matters: a request asked for twenty ideas across ten
      // fields writes two of each and the selection has nothing to choose
      // between. The same twenty across two fields gives it ten per field.
      final provider = _FakeProvider((r) => _ideas(10));
      await _generator(provider, fields: fields).generate();

      final asked = provider.requests.map(_fieldsIn).toList();

      expect(asked, hasLength(2), reason: 'twenty ideas in batches of ten');
      expect(asked.expand((f) => f).toSet(), fields.toSet(),
          reason: 'every field is covered');
      expect(asked.first.toSet().intersection(asked.last.toSet()), isEmpty,
          reason: 'and no field is asked for twice');
    });

    test('the request says how many ideas each field should get', () async {
      final provider = _FakeProvider((r) => _ideas(10));
      await _generator(provider, fields: fields).generate();

      expect(provider.requests.first.prompt, contains('5 in each'));
    });

    test('the schema asks for the field, so the answer can be grouped',
        () async {
      final provider = _FakeProvider((r) => _ideas(10));
      await _generator(provider, fields: fields).generate();

      expect(jsonEncode(provider.requests.first.jsonSchema), contains('field'));
    });

    test('an idea comes back carrying its field', () async {
      final provider = _FakeProvider((r) => _ideas(10, fields: _fieldsIn(r)));
      final result = await _generator(provider, fields: fields).generate();

      expect(result.ideas.map((i) => i.field).toSet(), fields.toSet());
    });

    test('a paraphrased field is put back on the list', () async {
      // Models paraphrase — "birds" comes back as "Birds" or "wild birds". A
      // field that does not match the list exactly is one the selection
      // cannot group by, and the batch quietly stops being spread.
      final provider = _FakeProvider(
        (r) => _ideas(10, fields: _fieldsIn(r), as: (f) => f.toUpperCase()),
      );
      final result = await _generator(provider, fields: fields).generate();

      expect(result.ideas.map((i) => i.field).toSet(), fields.toSet());
    });

    test('an unrecognisable field costs the batch nothing', () async {
      // Dropping the idea would cost a video over a word.
      final provider = _FakeProvider(
        (r) => _ideas(10, fields: const ['astrology']),
      );
      final result = await _generator(provider, fields: fields).generate();

      expect(result.ideas, hasLength(20));
      expect(result.ideas.map((i) => i.field).toSet(), isNot(contains('')),
          reason: 'each one is still filed somewhere');
    });

    test('an answer with no field at all is filed under the one asked for',
        () async {
      final provider = _FakeProvider((r) => _ideas(10));
      final result = await _generator(provider, fields: fields).generate();

      expect(result.ideas.every((i) => fields.contains(i.field)), isTrue);
    });

    test('more requests than fields still fills the count', () async {
      // Four requests, two fields: the tail has to ask for something.
      final provider = _FakeProvider((r) => _ideas(10));
      final result = await _generator(
        provider,
        fields: SubjectFields.pool.take(2).toList(),
        config: _config(total: 40, batchSize: 10),
      ).generate();

      expect(result.ideas, hasLength(40));
      expect(provider.requests.every((r) => _fieldsIn(r).isNotEmpty), isTrue);
    });
  });

  group('a batch on a single subject', () {
    test('is asked for exactly as it always was', () async {
      final provider = _FakeProvider((r) => _ideas(10));
      await _generator(provider).generate();

      expect(provider.requests.first.prompt, contains('Topic: Tigers'));
      expect(jsonEncode(provider.requests.first.jsonSchema),
          isNot(contains('field')));
    });

    test('produces ideas with no field, so nothing groups them', () async {
      final provider = _FakeProvider((r) => _ideas(10));
      final result = await _generator(provider).generate();

      expect(result.ideas.map((i) => i.field).toSet(), {''});
    });
  });
}
