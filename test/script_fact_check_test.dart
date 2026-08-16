import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// A writer that always produces the same valid script.
class _Writer implements LlmProvider {
  final List<String> prompts = [];

  @override
  String get id => 'writer';
  @override
  String get displayName => 'Writer';
  @override
  bool get isPaid => false;
  @override
  Future<void> ensureReady() async {}
  @override
  void close() {}

  @override
  Future<LlmResult> generateJson(LlmRequest request) async {
    prompts.add(request.prompt);
    return LlmResult(
      json: {
        'narration': 'Toasters pop to the left. Nobody knows why.',
        'scenes': [
          {
            'text': 'Toasters pop to the left.',
            'description': 'a toaster',
            'footage_type': 'stock',
            'search_queries': ['toaster kitchen', 'toaster close up'],
          },
          {
            'text': 'Nobody knows why.',
            'description': 'someone shrugging',
            'footage_type': 'stock',
            'search_queries': ['person shrugging', 'confused person'],
          },
        ],
      },
      usage: const LlmUsage(outputTokens: 10),
    );
  }
}

/// A checker whose verdicts the test dictates, one reply per call.
class _Checker implements LlmProvider {
  _Checker(this.replies);

  final List<List<Map<String, String>>> replies;
  int calls = 0;

  @override
  String get id => 'checker';
  @override
  String get displayName => 'Checker';
  @override
  bool get isPaid => false;
  @override
  Future<void> ensureReady() async {}
  @override
  void close() {}

  @override
  Future<LlmResult> generateJson(LlmRequest request) async {
    final reply = replies[calls.clamp(0, replies.length - 1)];
    calls++;
    return LlmResult(json: {'claims': reply}, usage: const LlmUsage());
  }
}

List<Map<String, String>> _verdicts(List<(String, String)> pairs) => [
      for (final (status, claim) in pairs)
        {'claim': claim, 'status': status, 'reason': 'a reason'},
    ];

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
      topic: 'Everyday objects',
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

Future<ScriptGenerationResult> _run(_Writer writer, _Checker? checker) =>
    ScriptGenerator(
      config: _config(),
      llm: writer,
      log: Logger(minLevel: LogLevel.error, useColor: false),
      factChecker: checker == null
          ? null
          : FactChecker(
              llm: checker,
              log: Logger(minLevel: LogLevel.error, useColor: false),
            ),
    ).generate([_idea(1)]);

void main() {
  test('a contradicted claim buys one rewrite', () async {
    final writer = _Writer();
    final checker = _Checker([
      _verdicts([('contradicted', 'Toasters pop to the left.')]),
      _verdicts([('supported', 'Toasters pop upward.')]),
    ]);

    await _run(writer, checker);

    expect(writer.prompts, hasLength(2), reason: 'the script was rewritten');
    expect(writer.prompts.last, contains('this claim is wrong'));
    expect(writer.prompts.last, contains('Toasters pop to the left.'));
  });

  test('the rewrite is told what the checker actually objected to', () async {
    final writer = _Writer();
    final checker = _Checker([
      _verdicts([('contradicted', 'Toasters pop to the left.')]),
      _verdicts([('supported', 'ok')]),
    ]);

    await _run(writer, checker);
    expect(writer.prompts.last, contains('a reason'));
  });

  test('doubt alone does not trigger a rewrite', () async {
    // Rewriting on doubt would churn nearly every script: plenty of true
    // statements simply cannot be confirmed, and a rewrite does not make them
    // more confirmable.
    final writer = _Writer();
    final checker = _Checker([
      _verdicts([('doubtful', 'Toasters pop to the left.')]),
    ]);

    final result = await _run(writer, checker);

    expect(writer.prompts, hasLength(1));
    expect(result.scripts.single.concerns, hasLength(1));
  });

  test('what survives the rewrite is carried to review', () async {
    final writer = _Writer();
    final checker = _Checker([
      _verdicts([('contradicted', 'Toasters pop to the left.')]),
      _verdicts([('contradicted', 'Still wrong.')]),
    ]);

    final result = await _run(writer, checker);

    // Accepted rather than discarded, but the person approving it is told.
    expect(result.scripts, hasLength(1));
    expect(result.scripts.single.concerns.single, contains('Still wrong.'));
  });

  test('a clean script carries no concerns', () async {
    final writer = _Writer();
    final checker = _Checker([
      _verdicts([('supported', 'Toasters exist.')]),
    ]);

    final result = await _run(writer, checker);
    expect(result.scripts.single.concerns, isEmpty);
  });

  test('with no checker the pipeline behaves exactly as before', () async {
    final writer = _Writer();
    final result = await _run(writer, null);

    expect(writer.prompts, hasLength(1));
    expect(result.scripts.single.concerns, isEmpty);
  });

  test('a script is checked only after its structure is accepted', () async {
    // Checking a script that is about to be thrown out for a broken scene
    // split would spend tokens on nothing.
    final writer = _Writer();
    final checker = _Checker([
      _verdicts([('supported', 'fine')]),
    ]);

    await _run(writer, checker);
    expect(checker.calls, 1);
  });
}
