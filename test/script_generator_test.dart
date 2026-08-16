import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// Returns canned replies in order, recording every prompt it was given.
class _FakeProvider implements LlmProvider {
  _FakeProvider(this.replies);

  final List<Map<String, dynamic>> replies;
  final List<String> prompts = [];
  int _call = 0;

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
    final reply = replies[_call.clamp(0, replies.length - 1)];
    _call++;
    return LlmResult(json: reply, usage: const LlmUsage(outputTokens: 10));
  }

  @override
  void close() {}
}

Map<String, dynamic> _goodReply() => {
      'narration': 'Tigers cannot purr properly. They roar at rivals instead.',
      'scenes': [
        {
          'text': 'Tigers cannot purr properly.',
          'description': 'close-up of a tiger',
          'footage_type': 'wildlife',
          'search_queries': ['tiger close up', 'tiger face'],
        },
        {
          'text': 'They roar at rivals instead.',
          'description': 'tiger roaring',
          'footage_type': 'wildlife',
          'search_queries': ['tiger roaring', 'tiger jungle'],
        },
      ],
    };

/// Scene text is paraphrased, so the coverage rule must reject it.
Map<String, dynamic> _badReply() => {
      'narration': 'Tigers cannot purr properly. They roar at rivals instead.',
      'scenes': [
        {
          'text': 'Tigers are unable to purr.',
          'description': 'close-up of a tiger',
          'footage_type': 'wildlife',
          'search_queries': ['tiger close up', 'tiger face'],
        },
        {
          'text': 'They roar at rivals instead.',
          'description': 'tiger roaring',
          'footage_type': 'wildlife',
          'search_queries': ['tiger roaring', 'tiger jungle'],
        },
      ],
    };

Idea _idea(int id) => Idea(
      id: id,
      title: 'Idea $id',
      hook: 'Hook $id',
      concept: 'Concept $id',
      viralScore: 80,
      curiosityScore: 80,
      shareabilityScore: 80,
      visualPotential: 80,
    );

AppConfig _config() => AppConfig(
      topic: 'Tigers',
      language: 'English',
      audience: 'viewers in the United States',
      ideas: IdeasConfig(
        numberOfIdeas: 10,
        batchSize: 10,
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
        bannedOpeners: const ['hello everyone'],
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

ScriptGenerator _generator(_FakeProvider provider) => ScriptGenerator(
      config: _config(),
      llm: provider,
      log: Logger(minLevel: LogLevel.error, useColor: false),
    );

void main() {
  test('a script keeps the number of the idea it came from', () async {
    // Everything downstream — metadata, approvals, the publish log — keys on
    // this number. When it was assigned by position instead, a resumed run
    // that added scripts renumbered the earlier ones, and metadata written
    // against the old numbers ended up describing different videos.
    final provider = _FakeProvider([_goodReply()]);
    final result = await _generator(provider).generate([_idea(4), _idea(9)]);

    expect(result.scripts.map((s) => s.id), [4, 9]);
    expect(result.scripts.map((s) => s.ideaId), [4, 9]);
  });

  test('the number does not depend on how many were generated', () async {
    final provider = _FakeProvider([_goodReply()]);

    final alone = await _generator(provider).generate([_idea(7)]);
    final together =
        await _generator(_FakeProvider([_goodReply()])).generate(
      [_idea(2), _idea(7)],
    );

    expect(alone.scripts.single.id, 7);
    expect(together.scripts.last.id, 7,
        reason: 'idea 7 is script 7 whether or not idea 2 came with it');
  });

  test('produces one script per idea when every reply is valid', () async {
    final provider = _FakeProvider([_goodReply()]);
    final result = await _generator(provider).generate([_idea(1), _idea(2)]);

    expect(result.scripts.length, 2);
    expect(result.skipped, isEmpty);
    expect(result.scripts.map((s) => s.ideaId), [1, 2]);
    expect(result.scripts.map((s) => s.id), [1, 2]);
  });

  test('derives timings and the hook', () async {
    final provider = _FakeProvider([_goodReply()]);
    final result = await _generator(provider).generate([_idea(1)]);

    final script = result.scripts.single;
    expect(script.hook, 'Tigers cannot purr properly.');
    expect(script.estimatedSeconds, greaterThan(0));
    expect(script.scenes.first.estimatedStart, 0);
    expect(script.scenes.last.estimatedEnd,
        closeTo(script.estimatedSeconds, 0.01));
  });

  test('retries once with the validator problems attached', () async {
    final provider = _FakeProvider([_badReply(), _goodReply()]);
    final result = await _generator(provider).generate([_idea(1)]);

    expect(result.scripts.length, 1);
    expect(provider.prompts.length, 2);
    expect(provider.prompts[1], contains('previous attempt was rejected'));
    expect(provider.prompts[1], contains('does not reconstruct the narration'));
  });

  test('gives up on an idea after the last attempt, and keeps going', () async {
    final provider = _FakeProvider([_badReply()]);
    final result = await _generator(provider).generate([_idea(1), _idea(2)]);

    expect(result.scripts, isEmpty);
    expect(result.skipped.length, 2);
    expect(result.skipped.first.ideaId, 1);
    expect(result.skipped.first.reasons, isNotEmpty);

    // Two ideas, each attempted the full number of times. Measured because
    // the count is what stops a hopeless idea costing money forever.
    expect(provider.prompts.length, 2 * ScriptGenerator.maxAttempts);
  });

  test('accumulates usage across calls', () async {
    final provider = _FakeProvider([_goodReply()]);
    final result = await _generator(provider).generate([_idea(1), _idea(2)]);

    expect(result.usage.outputTokens, 20);
  });
}
