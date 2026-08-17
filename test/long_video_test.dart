import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

LongScript _long({
  required List<int> sceneCounts,
  List<String>? titles,
}) {
  final names = titles ??
      [for (var i = 0; i < sceneCounts.length; i++) 'Part ${i + 1}'];

  return LongScript(
    script: Script(
      id: 1,
      ideaId: 1,
      title: 'The anchor',
      narration: 'A narration.',
      scenes: const [],
    ),
    outline: LongOutline(
      subject: 'the anchor',
      promise: 'It does not hold by weight.',
      sections: [
        for (final name in names) OutlineSection(title: name, covers: '...'),
      ],
    ),
    sectionSceneCounts: sceneCounts,
    usage: const LlmUsage(),
  );
}

void main() {
  group('chapters', () {
    test('start where the parts actually start', () {
      // Two scenes of 10s, then three of 20s.
      final long = _long(sceneCounts: [2, 3], titles: ['Opening', 'The turn']);
      final chapters = long.chaptersFrom([10, 10, 20, 20, 20]);

      expect(chapters.map((c) => c.title), ['Opening', 'The turn']);
      expect(chapters.map((c) => c.startSeconds), [0, 20]);
    });

    test('the first one sits at zero whatever the timings say', () {
      // YouTube ignores the whole list unless the first mark is 0:00.
      final chapters = _long(sceneCounts: [1, 1]).chaptersFrom([7.5, 9]);

      expect(chapters.first.timestamp, '0:00');
    });

    test('are built from measured lengths, not estimates', () {
      // The estimate and the synthesized voice disagree, and a chapter list
      // drifting by seconds per part is worse than none.
      final long = _long(sceneCounts: [1, 1, 1]);
      final measured = long.chaptersFrom([31.4, 62.9, 10]);

      expect(measured[1].timestamp, '0:31');
      expect(measured[2].timestamp, '1:34');
    });

    test('a part that could not be written takes its title with it', () {
      // Otherwise every chapter after the gap carries the name of the part
      // before it, which is worse than having no chapters.
      final long = _long(
        sceneCounts: [2, 0, 2],
        titles: ['Opening', 'The part that failed', 'The turn'],
      );
      final chapters = long.chaptersFrom([10, 10, 15, 15]);

      expect(chapters.map((c) => c.title), ['Opening', 'The turn']);
      expect(chapters.map((c) => c.startSeconds), [0, 20]);
    });

    test('a missing opening still leaves a mark at zero', () {
      final long = _long(
        sceneCounts: [0, 1, 1],
        titles: ['Never written', 'Second', 'Third'],
      );
      final chapters = long.chaptersFrom([30, 30]);

      expect(chapters.first.title, 'Second');
      expect(chapters.first.timestamp, '0:00');
    });

    test('run past an hour without losing the minutes', () {
      final chapters = _long(sceneCounts: [1, 1]).chaptersFrom([3725, 5]);

      expect(chapters.last.timestamp, '1:02:05');
    });
  });

  group('the outline', () {
    test('needs at least two parts to be a plan', () {
      final one = LongOutline.tryParse({
        'subject': 'the anchor',
        'promise': 'It digs in.',
        'sections': [
          {'title': 'All of it', 'covers': 'everything'},
        ],
      });

      expect(one, isNull, reason: 'one part is a script, not a plan');
    });

    test('drops a part that names nothing', () {
      final outline = LongOutline.tryParse({
        'subject': 'the anchor',
        'promise': 'It digs in.',
        'sections': [
          {'title': 'Opening', 'covers': 'what an anchor is for'},
          {'title': '', 'covers': 'nothing'},
          {'title': 'The turn', 'covers': 'why weight is not the point'},
        ],
      });

      expect(outline!.sections.map((s) => s.title), ['Opening', 'The turn']);
    });

    test('a reply with no subject is not a plan', () {
      expect(
        LongOutline.tryParse({
          'promise': 'It digs in.',
          'sections': [
            {'title': 'A', 'covers': 'a'},
            {'title': 'B', 'covers': 'b'},
          ],
        }),
        isNull,
      );
    });
  });

  group('the frame', () {
    VideoConfig video(String resolution) => VideoConfig(
          durationSeconds: 25,
          resolution: resolution,
          fps: 30,
        );

    test('is read off the configured resolution', () {
      expect(video('1920x1080').width, 1920);
      expect(video('1920x1080').height, 1080);
      expect(video('1920x1080').isLandscape, isTrue);
      expect(video('1080x1920').isLandscape, isFalse);
    });

    test('falls back to vertical when the setting is unreadable', () {
      // A typo must not silently decide the orientation, and with it which
      // way round every stock clip is asked for.
      expect(video('not a size').frame, (1080, 1920));
      expect(video('').isLandscape, isFalse);
    });
  });

  group('the shape bonus', () {
    StockClip clip({required int width, required int height}) => StockClip(
          id: 1,
          url: 'https://example.com/1.mp4',
          pageUrl: 'https://www.pexels.com/video/anchor-chain-harbour-1/',
          width: width,
          height: height,
          durationSeconds: 12,
        );

    final tall = clip(width: 1080, height: 1920);
    final wide = clip(width: 1920, height: 1080);

    test('follows the video, not a fixed preference for portrait', () {
      const query = 'anchor chain harbour';

      expect(
        ClipScorer.score(wide, query, landscape: true),
        greaterThan(ClipScorer.score(tall, query, landscape: true)),
        reason: 'a horizontal video wants a horizontal clip',
      );
      expect(
        ClipScorer.score(tall, query),
        greaterThan(ClipScorer.score(wide, query)),
        reason: 'and a vertical one still wants a vertical clip',
      );
    });
  });

  group('how long six minutes is', () {
    // The first long video was written against the configured 2.6 words a
    // second and came out at 4:19, because the voice reads at 3.5. The
    // number has to come from the voice that will read it.

    test('the measured voice reads faster than the config assumed', () {
      // 895 words read in 258.9 seconds at speed 1.3.
      const measured = 895 / 258.9;
      expect(KokoroTts.baseWordsPerMinute * 1.3 / 60, closeTo(measured, 0.05));
      expect(measured, greaterThan(2.6),
          reason: 'which is why six minutes came out as 4:19');
    });

    test('the writer asks for words at the pace it was given', () async {
      final slow = _FakeLlm();
      final fast = _FakeLlm();

      await LongWriter(
        config: _config(),
        llm: slow,
        log: _quiet(),
        wordsPerSecond: 2.6,
      ).write(subject: 'the anchor', totalSeconds: 360);

      await LongWriter(
        config: _config(),
        llm: fast,
        log: _quiet(),
        wordsPerSecond: SayTts.defaultWordsPerMinute / 60,
      ).write(subject: 'the anchor', totalSeconds: 360);

      expect(_wordsAskedFor(fast), greaterThan(_wordsAskedFor(slow)),
          reason: 'a faster voice needs more words to fill six minutes');
    });

    test('the pace defaults to the config when no voice says otherwise', () {
      final writer = LongWriter(
        config: _config(),
        llm: _FakeLlm(),
        log: _quiet(),
      );

      expect(writer.wordsPerSecond, _config().scripts.wordsPerSecond);
    });
  });
}

/// A logger that keeps the run's banner out of the test output.
Logger _quiet() =>
    Logger(minLevel: LogLevel.error, useColor: false, sink: (_) {});

/// The word count the first part was asked for.
int _wordsAskedFor(_FakeLlm llm) {
  final prompt = llm.prompts.last;
  final match = RegExp(r'Write about (\d+) words').firstMatch(prompt);
  return int.parse(match!.group(1)!);
}

/// Plans two parts, then answers every part request with the same stub.
class _FakeLlm implements LlmProvider {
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
  void close() {}

  @override
  Future<LlmResult> generateJson(LlmRequest request) async {
    prompts.add(request.prompt);

    if (request.prompt.startsWith('The thing:')) {
      return LlmResult(
        json: const {
          'subject': 'the anchor',
          'promise': 'It does not hold by weight.',
          'sections': [
            {'title': 'Opening', 'covers': 'what it looks like'},
            {'title': 'The turn', 'covers': 'why weight is not the point'},
          ],
        },
        usage: const LlmUsage(),
      );
    }

    // Deliberately not a valid part: this test reads the prompts, and a
    // rejected answer still records what was asked for.
    return LlmResult(json: const {}, usage: const LlmUsage());
  }
}

AppConfig _config() => AppConfig(
      topic: 'Anchors',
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
        minScenes: 3,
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
        retryCount: 1,
        timeout: const Duration(seconds: 30),
      ),
    );
