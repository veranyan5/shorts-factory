import 'dart:io';

import 'package:yaml/yaml.dart';

/// Typed view over config.yaml. Every field has a default so a partial config
/// file still runs.
class AppConfig {
  AppConfig({
    required this.topic,
    required this.language,
    required this.audience,
    required this.ideas,
    required this.video,
    required this.scripts,
    required this.voice,
    required this.footage,
    required this.factCheck,
    required this.schedule,
    required this.render,
    required this.llm,
    required this.network,
  });

  final String topic;
  final String language;

  /// Who the video is for. Ad rates follow the viewer's country, not the
  /// creator's, so steering the audience is the only lever on RPM that the
  /// content itself controls.
  final String audience;

  final IdeasConfig ideas;
  final VideoConfig video;
  final ScriptsConfig scripts;
  final VoiceConfig voice;
  final FootageConfig footage;
  final FactCheckConfig factCheck;
  final ScheduleConfig schedule;
  final RenderConfig render;
  final LlmConfig llm;
  final NetworkConfig network;

  static AppConfig load(String configFilePath) {
    final file = File(configFilePath);
    if (!file.existsSync()) {
      throw ConfigException('Config file not found: $configFilePath');
    }

    final Map<String, dynamic> root;
    try {
      final parsed = loadYaml(file.readAsStringSync());
      root = _asMap(parsed);
    } on YamlException catch (e) {
      throw ConfigException('config.yaml is not valid YAML: ${e.message}');
    }

    final ideasNode = _asMap(root['ideas']);
    final weightsNode = _asMap(ideasNode['weights']);
    final videoNode = _asMap(root['video']);
    final scriptsNode = _asMap(root['scripts']);
    final voiceNode = _asMap(root['voice']);
    final footageNode = _asMap(root['footage']);
    final factNode = _asMap(root['fact_check']);
    final scheduleNode = _asMap(root['schedule']);
    final renderNode = _asMap(root['render']);
    final musicNode = _asMap(root['music']);
    final llmNode = _asMap(root['llm']);
    final networkNode = _asMap(root['network']);

    final config = AppConfig(
      topic: _string(root['topic'], 'Interesting facts about tigers'),
      language: _string(root['language'], 'English'),
      audience: _string(root['audience'], 'a general international audience'),
      ideas: IdeasConfig(
        numberOfIdeas: _int(ideasNode['number_of_ideas'], 100),
        batchSize: _int(ideasNode['batch_size'], 20),
        numberOfSelectedIdeas: _int(ideasNode['number_of_selected_ideas'], 10),
        duplicateThreshold: _double(ideasNode['duplicate_threshold'], 0.60),
        oneFieldPerVideo: _bool(ideasNode['one_field_per_video'], false),
        weights: ScoreWeights(
          viral: _double(weightsNode['viral'], 0.30),
          curiosity: _double(weightsNode['curiosity'], 0.30),
          shareability: _double(weightsNode['shareability'], 0.20),
          visual: _double(weightsNode['visual'], 0.20),
        ),
      ),
      video: VideoConfig(
        durationSeconds: _int(videoNode['duration_seconds'], 25),
        resolution: _string(videoNode['resolution'], '1080x1920'),
        fps: _int(videoNode['fps'], 30),
      ),
      scripts: ScriptsConfig(
        minScenes: _int(scriptsNode['min_scenes'], 3),
        maxScenes: _int(scriptsNode['max_scenes'], 6),
        minQueriesPerScene: _int(scriptsNode['min_queries_per_scene'], 2),
        maxQueriesPerScene: _int(scriptsNode['max_queries_per_scene'], 5),
        wordsPerSecond: _double(scriptsNode['words_per_second'], 2.6),
        durationTolerance: _double(scriptsNode['duration_tolerance'], 1.2),
        callToAction: _bool(scriptsNode['call_to_action'], true),
        bannedOpeners: _stringList(
          scriptsNode['banned_openers'],
          ScriptsConfig.defaultBannedOpeners,
        ),
      ),
      voice: VoiceConfig(
        provider: _string(voiceNode['provider'], 'say'),
        elevenlabsVoice: _string(voiceNode['elevenlabs_voice'], 'sarah'),
        elevenlabsModel: _string(
          voiceNode['elevenlabs_model'],
          'eleven_multilingual_v2',
        ),
        sayVoice: _string(voiceNode['say_voice'], 'Samantha'),
        kokoroVoice: _string(voiceNode['kokoro_voice'], 'am_michael'),
        kokoroSpeed: _double(voiceNode['kokoro_speed'], 1.0),
        sayWordsPerMinute: voiceNode['say_words_per_minute'] == null
            ? null
            : _int(voiceNode['say_words_per_minute'], 175),
      ),
      footage: FootageConfig(
        llmSelection: _bool(footageNode['llm_selection'], true),
        clipsPerQuery: _int(footageNode['clips_per_query'], 15),
        shortlistSize: _int(footageNode['shortlist_size'], 12),
        maxWeakScenes: _int(footageNode['max_weak_scenes'], 1),
        // Falls back to whatever writes the scripts, so leaving the key out
        // keeps the behaviour a run had before this option existed.
        provider: _string(
          footageNode['provider'],
          _string(llmNode['provider'], 'claude'),
        ),
        claudeModel:
            _string(footageNode['claude_model'], 'claude-haiku-4-5'),
        ollamaModel: _string(footageNode['ollama_model'], 'gemma3:12b'),
        geminiModel:
            _string(footageNode['gemini_model'], 'gemini-3.1-flash-lite'),
      ),
      schedule: ScheduleConfig(
        enabled: _bool(scheduleNode['enabled'], false),
        slots: _stringList(scheduleNode['slots'], const []),
      ),
      factCheck: FactCheckConfig(
        enabled: _bool(factNode['enabled'], true),
        provider: _string(factNode['provider'], 'claude'),
        claudeModel: _string(factNode['claude_model'], 'claude-haiku-4-5'),
        ollamaModel: _string(factNode['ollama_model'], 'gemma3:12b'),
        geminiModel:
            _string(factNode['gemini_model'], 'gemini-3.1-flash-lite'),
      ),
      render: RenderConfig(
        motion: _bool(renderNode['motion'], true),
        transitionSeconds: _double(renderNode['transition_seconds'], 0.4),
        subtitleMarginV: _int(renderNode['subtitle_margin'], 440),
        subtitleStyle: _string(renderNode['subtitle_style'], 'word'),
        subtitleFontSize: _int(renderNode['subtitle_font_size'], 96),
        musicEnabled: _bool(musicNode['enabled'], false),
        musicVolume: _double(musicNode['volume'], 0.12),
      ),
      llm: LlmConfig(
        provider: _string(llmNode['provider'], 'claude'),
        claudeModel: _string(llmNode['claude_model'], 'claude-opus-5'),
        ollamaModel: _string(llmNode['ollama_model'], 'llama3.1:8b'),
        geminiModel:
            _string(llmNode['gemini_model'], 'gemini-3.1-flash-lite'),
        ollamaHost: _string(llmNode['ollama_host'], 'http://localhost:11434'),
        maxTokens: _int(llmNode['max_tokens'], 16000),
        effort: _string(llmNode['effort'], 'low'),
      ),
      network: NetworkConfig(
        retryCount: _int(networkNode['retry_count'], 4),
        timeout: Duration(
          seconds: _int(networkNode['timeout_seconds'], 180),
        ),
      ),
    );

    config._validate();
    return config;
  }

  void _validate() {
    if (topic.trim().isEmpty) {
      throw ConfigException('`topic` must not be empty.');
    }
    if (ideas.numberOfIdeas < 1) {
      throw ConfigException('`ideas.number_of_ideas` must be at least 1.');
    }
    if (ideas.batchSize < 1) {
      throw ConfigException('`ideas.batch_size` must be at least 1.');
    }
    if (ideas.numberOfSelectedIdeas < 1) {
      throw ConfigException(
        '`ideas.number_of_selected_ideas` must be at least 1.',
      );
    }
    if (ideas.duplicateThreshold < 0 || ideas.duplicateThreshold > 1) {
      throw ConfigException(
        '`ideas.duplicate_threshold` must be between 0.0 and 1.0.',
      );
    }
    final weightSum = ideas.weights.sum;
    if ((weightSum - 1.0).abs() > 0.001) {
      throw ConfigException(
        '`ideas.weights` must sum to 1.0 (currently ${weightSum.toStringAsFixed(3)}).',
      );
    }
    if (scripts.minScenes < 1) {
      throw ConfigException('`scripts.min_scenes` must be at least 1.');
    }
    if (scripts.maxScenes < scripts.minScenes) {
      throw ConfigException(
        '`scripts.max_scenes` must be greater than or equal to '
        '`scripts.min_scenes`.',
      );
    }
    if (scripts.minQueriesPerScene < 1) {
      throw ConfigException(
        '`scripts.min_queries_per_scene` must be at least 1.',
      );
    }
    if (scripts.maxQueriesPerScene < scripts.minQueriesPerScene) {
      throw ConfigException(
        '`scripts.max_queries_per_scene` must be greater than or equal to '
        '`scripts.min_queries_per_scene`.',
      );
    }
    if (scripts.wordsPerSecond <= 0) {
      throw ConfigException('`scripts.words_per_second` must be positive.');
    }
    if (scripts.durationTolerance < 1.0) {
      throw ConfigException(
        '`scripts.duration_tolerance` must be at least 1.0.',
      );
    }
    if (network.retryCount < 1) {
      throw ConfigException('`network.retry_count` must be at least 1.');
    }
    const providers = {'claude', 'gemini', 'ollama', 'mock'};
    if (!providers.contains(llm.provider)) {
      throw ConfigException(
        '`llm.provider` must be one of ${providers.join(", ")} '
        '(got "${llm.provider}").',
      );
    }
  }

  /// CLI flags override the file without mutating it.
  AppConfig copyWith({
    String? topic,
    int? numberOfIdeas,
    String? llmProvider,
    String? voiceProvider,
  }) {
    return AppConfig(
      topic: topic ?? this.topic,
      language: language,
      audience: audience,
      ideas: numberOfIdeas == null
          ? ideas
          : ideas.copyWith(numberOfIdeas: numberOfIdeas),
      video: video,
      scripts: scripts,
      factCheck: factCheck,
      schedule: schedule,
      voice: voiceProvider == null
          ? voice
          : voice.copyWith(provider: voiceProvider),
      footage: footage,
      render: render,
      llm: llmProvider == null ? llm : llm.copyWith(provider: llmProvider),
      network: network,
    );
  }
}

class IdeasConfig {
  IdeasConfig({
    required this.numberOfIdeas,
    required this.batchSize,
    required this.numberOfSelectedIdeas,
    required this.duplicateThreshold,
    required this.weights,
    this.oneFieldPerVideo = false,
  });

  final int numberOfIdeas;
  final int batchSize;
  final int numberOfSelectedIdeas;
  final double duplicateThreshold;
  final ScoreWeights weights;

  /// Whether the batch is spread across fields, one video each, instead of
  /// being written on a single subject.
  final bool oneFieldPerVideo;

  IdeasConfig copyWith({int? numberOfIdeas}) => IdeasConfig(
        numberOfIdeas: numberOfIdeas ?? this.numberOfIdeas,
        batchSize: batchSize,
        numberOfSelectedIdeas: numberOfSelectedIdeas,
        duplicateThreshold: duplicateThreshold,
        weights: weights,
        oneFieldPerVideo: oneFieldPerVideo,
      );
}

class ScoreWeights {
  ScoreWeights({
    required this.viral,
    required this.curiosity,
    required this.shareability,
    required this.visual,
  });

  final double viral;
  final double curiosity;
  final double shareability;
  final double visual;

  double get sum => viral + curiosity + shareability + visual;
}

class VideoConfig {
  VideoConfig({
    required this.durationSeconds,
    required this.resolution,
    required this.fps,
  });

  final int durationSeconds;
  final String resolution;
  final int fps;

  /// The frame, read off [resolution]. Falls back to a vertical 1080x1920 for
  /// anything unreadable, since that is the shape this pipeline was built for
  /// and a malformed setting should not decide the orientation silently.
  (int, int) get frame {
    final match = RegExp(r'^\s*(\d+)\s*[xX×]\s*(\d+)\s*$').firstMatch(resolution);
    if (match == null) return (1080, 1920);
    return (int.parse(match.group(1)!), int.parse(match.group(2)!));
  }

  int get width => frame.$1;
  int get height => frame.$2;

  /// Which way round the video is. It decides more than the render: the stock
  /// libraries are asked for one orientation or the other, and a clip in the
  /// wrong shape is either cropped to a strip of itself or pillarboxed.
  bool get isLandscape => width > height;
}

class ScriptsConfig {
  ScriptsConfig({
    required this.minScenes,
    required this.maxScenes,
    required this.minQueriesPerScene,
    required this.maxQueriesPerScene,
    required this.wordsPerSecond,
    required this.durationTolerance,
    required this.bannedOpeners,
    required this.callToAction,
  });

  final int minScenes;
  final int maxScenes;
  final int minQueriesPerScene;
  final int maxQueriesPerScene;

  /// Narration pace used to estimate durations locally. Language dependent.
  final double wordsPerSecond;

  /// A script may exceed the target duration by this factor before it is
  /// rejected. 1.2 means "up to 20% over".
  final double durationTolerance;

  /// Lowercased at parse time so the validator compares like with like.
  final List<String> bannedOpeners;

  /// Whether the narration ends by asking for a reply.
  ///
  /// Comments are the strongest signal short-form ranking reacts to, and a
  /// question tied to what the video just said earns them. A generic "comment
  /// below" does not, and costs a second of a twenty-five second video.
  final bool callToAction;

  static const defaultBannedOpeners = [
    'hello everyone',
    'did you know',
    'today we',
    'in this video',
    'welcome back',
  ];
}

class RenderConfig {
  RenderConfig({
    required this.motion,
    required this.transitionSeconds,
    required this.subtitleMarginV,
    required this.subtitleStyle,
    required this.subtitleFontSize,
    required this.musicEnabled,
    required this.musicVolume,
  });

  /// Slow zoom or pan on each scene, so near-static stock does not read as a
  /// slideshow.
  final bool motion;

  /// Cross-fade length between scenes; 0 gives hard cuts.
  final double transitionSeconds;

  /// How far above the bottom of the frame captions sit, in pixels of the
  /// 1080x1920 output. Raise it to clear the player's own overlays.
  final int subtitleMarginV;

  /// `word` shows one word at a time; `lines` shows a two-line card; `none`
  /// leaves the picture alone and writes the subtitles to a file beside the
  /// video.
  final String subtitleStyle;
  final int subtitleFontSize;

  RenderConfig copyWith({String? subtitleStyle}) => RenderConfig(
        motion: motion,
        transitionSeconds: transitionSeconds,
        subtitleMarginV: subtitleMarginV,
        subtitleStyle: subtitleStyle ?? this.subtitleStyle,
        subtitleFontSize: subtitleFontSize,
        musicEnabled: musicEnabled,
        musicVolume: musicVolume,
      );

  final bool musicEnabled;
  final double musicVolume;
}

class FootageConfig {
  FootageConfig({
    required this.llmSelection,
    required this.clipsPerQuery,
    required this.shortlistSize,
    required this.maxWeakScenes,
    required this.provider,
    required this.claudeModel,
    required this.ollamaModel,
    required this.geminiModel,
  });

  /// Let the model re-rank the shortlist. Off falls back to word overlap,
  /// which is free and offline but cannot tell matching words from matching
  /// meaning.
  final bool llmSelection;

  final int clipsPerQuery;
  final int shortlistSize;

  /// How many scenes may go without matching footage before the script is not
  /// worth rendering.
  ///
  /// Some topics simply cannot be shown with stock video — an abstract idea,
  /// a historical event nobody filmed. Rendering those wastes minutes and
  /// produces a video with nothing to look at, so it is cheaper to find out
  /// from the search results and move on to the next idea.
  final int maxWeakScenes;

  /// Which backend picks the clip, independent of the one writing scripts.
  ///
  /// This is the most frequent model call in the pipeline — one per scene,
  /// dozens per batch — and the easiest: choose between twelve descriptions.
  /// Paying a writing-grade model for it is the single largest avoidable
  /// cost in a run.
  final String provider;

  final String claudeModel;
  final String ollamaModel;
  final String geminiModel;
}

/// Checking the facts in a finished narration.
///
/// Deliberately its own provider and model rather than reusing `llm`: a model
/// asked to check its own work defends it, because the same gap in knowledge
/// that produced the invented detail also makes it look correct on review.
/// When approved videos become visible.
///
/// Uploading a batch takes seconds; releasing it should not. Videos published
/// together compete in the same feed, and a channel posting ten things at once
/// reads as automated to viewers as much as to YouTube.
class ScheduleConfig {
  ScheduleConfig({required this.enabled, required this.slots});

  final bool enabled;

  /// Times of day in the operator's own timezone, as `HH:MM`.
  final List<String> slots;
}

class FactCheckConfig {
  FactCheckConfig({
    required this.enabled,
    required this.provider,
    required this.claudeModel,
    required this.ollamaModel,
    required this.geminiModel,
  });

  final bool enabled;

  /// `claude`, `ollama` or `mock`, independent of the writing provider.
  final String provider;

  /// Haiku by default: the cheapest model in the range, and checking a claim
  /// is a far smaller job than inventing one.
  final String claudeModel;

  final String ollamaModel;
  final String geminiModel;
}

class VoiceConfig {
  VoiceConfig({
    required this.provider,
    required this.elevenlabsVoice,
    required this.elevenlabsModel,
    required this.sayVoice,
    required this.kokoroVoice,
    required this.kokoroSpeed,
    this.sayWordsPerMinute,
  });

  /// "elevenlabs" (paid, sounds human) or "say" (free, offline, synthetic).
  final String provider;

  /// A friendly name from [ElevenLabsTts.knownVoices] or a raw voice id.
  final String elevenlabsVoice;
  final String elevenlabsModel;

  /// Must be named explicitly — `say` otherwise picks a voice by system
  /// locale and reads English with whatever accent that implies.
  final String sayVoice;
  final int? sayWordsPerMinute;

  /// Accent and gender are encoded in the name: a/b for American/British,
  /// f/m for female/male — `am_michael`, `bm_george`, `af_bella`.
  final String kokoroVoice;
  final double kokoroSpeed;

  VoiceConfig copyWith({String? provider}) => VoiceConfig(
        provider: provider ?? this.provider,
        elevenlabsVoice: elevenlabsVoice,
        elevenlabsModel: elevenlabsModel,
        sayVoice: sayVoice,
        sayWordsPerMinute: sayWordsPerMinute,
        kokoroVoice: kokoroVoice,
        kokoroSpeed: kokoroSpeed,
      );
}

class LlmConfig {
  LlmConfig({
    required this.provider,
    required this.claudeModel,
    required this.ollamaModel,
    required this.geminiModel,
    required this.ollamaHost,
    required this.maxTokens,
    required this.effort,
  });

  final String provider;
  final String claudeModel;
  final String ollamaModel;

  /// Used when provider is "gemini". The cheapest hosted option here.
  final String geminiModel;

  final String ollamaHost;
  final int maxTokens;
  final String effort;

  LlmConfig copyWith({String? provider}) => LlmConfig(
        provider: provider ?? this.provider,
        claudeModel: claudeModel,
        ollamaModel: ollamaModel,
        geminiModel: geminiModel,
        ollamaHost: ollamaHost,
        maxTokens: maxTokens,
        effort: effort,
      );
}

class NetworkConfig {
  NetworkConfig({required this.retryCount, required this.timeout});

  final int retryCount;
  final Duration timeout;
}

class ConfigException implements Exception {
  ConfigException(this.message);

  final String message;

  @override
  String toString() => 'Config error: $message';
}

Map<String, dynamic> _asMap(Object? node) {
  if (node is YamlMap) {
    return {for (final entry in node.entries) entry.key.toString(): entry.value};
  }
  if (node is Map) {
    return {for (final entry in node.entries) entry.key.toString(): entry.value};
  }
  return const {};
}

String _string(Object? value, String fallback) =>
    value == null ? fallback : value.toString();

int _int(Object? value, int fallback) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? fallback;
}

bool _bool(Object? value, bool fallback) {
  if (value is bool) return value;
  if (value == null) return fallback;
  final text = value.toString().trim().toLowerCase();
  if (text == 'true') return true;
  if (text == 'false') return false;
  return fallback;
}

double _double(Object? value, double fallback) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '') ?? fallback;
}

List<String> _stringList(Object? value, List<String> fallback) {
  if (value is! List || value.isEmpty) return fallback;
  return value
      .map((item) => item.toString().trim().toLowerCase())
      .where((item) => item.isNotEmpty)
      .toList();
}
