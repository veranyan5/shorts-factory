/// When each word is spoken, within its scene.
class WordTiming {
  WordTiming({required this.text, required this.start, required this.end});

  final String text;
  final double start;
  final double end;

  double get seconds => end - start;
}

/// One synthesized scene: the audio file and how long it actually runs.
class VoiceClip {
  VoiceClip({
    required this.index,
    required this.path,
    required this.seconds,
    required this.text,
    this.words,
  });

  final int index;
  final String path;

  /// Measured from the rendered audio, not estimated from word count.
  /// This is what every later cut is aligned to.
  final double seconds;

  final String text;

  /// Per-word timings when the backend reports them. Null means the renderer
  /// has to estimate, which is good enough for captions but not exact.
  final List<WordTiming>? words;

  /// Splits the scene's duration across its words by length, for backends
  /// that return audio but no alignment. Longer words take proportionally
  /// longer to say, which tracks real speech closely enough to read as
  /// synchronised.
  List<WordTiming> get wordTimings {
    final reported = words;
    if (reported != null && reported.isNotEmpty) return reported;

    final tokens = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    if (tokens.isEmpty) return const [];

    final weights = tokens.map((w) => w.length + 1).toList();
    final total = weights.fold<int>(0, (sum, w) => sum + w);

    final timings = <WordTiming>[];
    var cursor = 0.0;
    var i = 0;
    for (final token in tokens) {
      final span = seconds * weights[i] / total;
      timings.add(WordTiming(text: token, start: cursor, end: cursor + span));
      cursor += span;
      i++;
    }
    return timings;
  }
}

/// Contract every text-to-speech backend implements.
///
/// Scene-by-scene synthesis is deliberate: each scene's real duration comes
/// from its own audio file, so footage can never drift out of sync with the
/// narration, and subtitle timings are exact without speech recognition.
abstract class TtsProvider {
  /// Shown in the run banner, e.g. "ElevenLabs (Rachel)".
  String get displayName;

  /// Drives the FREE/PAID label and cost reporting.
  bool get isPaid;

  /// Fails fast with a readable message when a key or binary is missing,
  /// before any scene is rendered.
  Future<void> ensureReady();

  Future<VoiceClip> synthesize({
    required int index,
    required String text,
    required String outputPath,
  });

  /// File extension this backend writes, without the dot.
  String get fileExtension;

  /// Roughly how fast this voice reads, in words per second.
  ///
  /// Used to decide how many words to ask for before any of them are spoken.
  /// It has to come from the voice rather than from a setting, because the
  /// setting was guessed once and then quietly wrong for every voice: a six
  /// minute video written against 2.6 words a second came out at four minutes
  /// and nineteen seconds, because the voice actually reads at 3.5.
  ///
  /// Measured, not nominal. macOS `say` is documented at 175 words a minute
  /// and reads 208 of them.
  double get wordsPerSecond => 2.6;

  void close();
}
