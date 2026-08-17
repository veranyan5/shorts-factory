import 'dart:io';

import '../core/retry.dart';
import '../render/ffmpeg.dart';
import 'tts_provider.dart';

/// Text-to-speech via the macOS `say` binary.
///
/// Free, offline and preinstalled on every Mac, which makes it the fallback
/// when no API key is configured. It sounds like a speech synthesizer, so it
/// is for testing the pipeline rather than for anything published.
///
/// The voice must be named explicitly: with no `-v`, `say` picks the voice
/// matching the *system* locale, so on a Russian-localized Mac an English
/// script is read with a Russian accent.
class SayTts implements TtsProvider {
  SayTts({
    required Ffmpeg ffmpeg,
    this.voice = 'Samantha',
    this.wordsPerMinute,
  }) : _ffmpeg = ffmpeg;

  /// A `say -v` voice name.
  final String voice;

  /// `say -r`. Null uses the system default (~175 wpm).
  final int? wordsPerMinute;

  /// Measured over a 895 word narration that ran 258.9 seconds at the default
  /// rate. The documented 175 is the rate `say` claims, not the one it reads.
  static const defaultWordsPerMinute = 208;

  @override
  double get wordsPerSecond => (wordsPerMinute ?? defaultWordsPerMinute) / 60;

  final Ffmpeg _ffmpeg;

  @override
  String get displayName => 'macOS say ($voice)';

  @override
  bool get isPaid => false;

  @override
  String get fileExtension => 'wav';

  @override
  Future<void> ensureReady() async {
    final result = await Process.run('say', ['-v', '?']);
    if (result.exitCode != 0) {
      throw PermanentFailure('`say` is unavailable on this machine.');
    }

    final installed = result.stdout.toString();
    // Voice names can carry a localized suffix, e.g. "Eddy (English (UK))",
    // so match on the leading name only.
    final found = installed
        .split('\n')
        .any((line) => line.trimLeft().toLowerCase().startsWith(
              voice.toLowerCase(),
            ));

    if (!found) {
      throw PermanentFailure(
        'Voice "$voice" is not installed. List available voices with: '
        'say -v "?"',
      );
    }
  }

  @override
  Future<VoiceClip> synthesize({
    required int index,
    required String text,
    required String outputPath,
  }) async {
    File(outputPath).parent.createSync(recursive: true);

    final args = <String>[
      '-v', voice,
      if (wordsPerMinute != null) ...['-r', '$wordsPerMinute'],
      '-o', outputPath,
      // Uncompressed WAV — no lossy round trip before the final mux.
      // AIFF would need big-endian (BEI16); `say` rejects LEI16 for it.
      '--data-format=LEI16@22050',
      text,
    ];

    final result = await Process.run('say', args);
    if (result.exitCode != 0) {
      throw PermanentFailure('say failed for scene $index: ${result.stderr}');
    }

    return VoiceClip(
      index: index,
      path: outputPath,
      seconds: await _ffmpeg.probeDuration(outputPath),
      text: text,
    );
  }

  @override
  void close() {}
}
