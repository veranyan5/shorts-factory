import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/retry.dart';
import '../render/ffmpeg.dart';
import 'tts_provider.dart';

/// Neural text-to-speech with Kokoro, running locally.
///
/// Free, offline and unmetered — the only backend here with no quota to run
/// out of. Quality sits well above macOS `say` and close enough to a paid API
/// for narration, which makes it the right default once volume matters.
///
/// The model lives in Python, so this shells out to [bridgeScript]. Loading
/// the weights takes several seconds, so the process is started once and kept
/// alive for the whole run: a video has five or six scenes, and paying that
/// cost per scene would dominate the render.
class KokoroTts implements TtsProvider {
  KokoroTts({
    required Ffmpeg ffmpeg,
    required this.pythonPath,
    required this.bridgeScript,
    required this.venvPath,
    this.voice = 'am_michael',
    this.speed = 1.0,
  }) : _ffmpeg = ffmpeg;

  /// Interpreter inside the project's own virtual environment.
  final String pythonPath;
  final String bridgeScript;

  /// Passed through as `VIRTUAL_ENV`. Kokoro installs a spaCy model on first
  /// use and needs to see the environment it should install into.
  final String venvPath;

  /// One of the model's 28 voices, e.g. `am_michael`, `bm_george`, `af_bella`.
  /// The first letter is the accent (a = American, b = British), the second
  /// the gender.
  final String voice;

  final double speed;

  final Ffmpeg _ffmpeg;

  Process? _process;
  StreamQueue<String>? _replies;

  @override
  String get displayName => 'Kokoro ($voice, local)';

  @override
  bool get isPaid => false;

  @override
  String get fileExtension => 'wav';

  /// Measured: a 895 word narration read at speed 1.3 ran 258.9 seconds,
  /// which is 160 words a minute at speed 1.0. The speed setting scales it
  /// directly.
  static const baseWordsPerMinute = 160;

  @override
  double get wordsPerSecond => baseWordsPerMinute * speed / 60;

  @override
  Future<void> ensureReady() async {
    if (!File(pythonPath).existsSync()) {
      throw PermanentFailure(
        'Kokoro is not installed. Set it up with:\n'
        '  brew install uv espeak-ng\n'
        '  uv venv $venvPath --python 3.12\n'
        '  VIRTUAL_ENV=$venvPath uv pip install kokoro soundfile "misaki[en]"',
      );
    }
    if (!File(bridgeScript).existsSync()) {
      throw PermanentFailure('Missing bridge script: $bridgeScript');
    }
    await _start();
  }

  Future<void> _start() async {
    if (_process != null) return;

    final process = await Process.start(
      pythonPath,
      [bridgeScript],
      environment: {'VIRTUAL_ENV': venvPath},
    );
    _process = process;

    // Model load warnings are noise; only a crash is worth surfacing.
    process.stderr.drain<void>();

    _replies = StreamQueue(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );

    final ready = await _replies!.next.timeout(
      const Duration(seconds: 180),
      onTimeout: () => throw PermanentFailure(
        'Kokoro did not start within 180s. First run downloads the model, '
        'which can be slow; try again once it is cached.',
      ),
    );

    final decoded = jsonDecode(ready);
    if (decoded is! Map || decoded['ready'] != true) {
      throw PermanentFailure('Kokoro failed to start: $ready');
    }
  }

  @override
  Future<VoiceClip> synthesize({
    required int index,
    required String text,
    required String outputPath,
  }) async {
    await _start();
    File(outputPath).parent.createSync(recursive: true);

    final request = jsonEncode({
      'text': text,
      'out': outputPath,
      'voice': voice,
      'speed': speed,
    });
    _process!.stdin.writeln(request);
    await _process!.stdin.flush();

    final reply = await _replies!.next.timeout(
      const Duration(seconds: 120),
      onTimeout: () => throw TransientFailure(
        'Kokoro timed out on scene $index.',
      ),
    );

    final decoded = jsonDecode(reply);
    if (decoded is! Map || decoded['ok'] != true) {
      final error = decoded is Map ? decoded['error'] : reply;
      throw PermanentFailure('Kokoro failed on scene $index: $error');
    }

    return VoiceClip(
      index: index,
      path: outputPath,
      // Measured from the file rather than trusting the reported length —
      // everything downstream is cut against the real audio.
      seconds: await _ffmpeg.probeDuration(outputPath),
      text: text,
    );
  }

  @override
  void close() {
    _replies?.cancel();
    _process?.kill();
    _process = null;
    _replies = null;
  }
}

/// Minimal pull-based reader over a stream of lines.
///
/// The request/reply protocol needs to await exactly one line at a time, and
/// a plain `listen` cannot do that without buffering machinery of its own.
class StreamQueue<T> {
  StreamQueue(Stream<T> stream) {
    _subscription = stream.listen(
      (event) {
        if (_waiting.isNotEmpty) {
          _waiting.removeAt(0).complete(event);
        } else {
          _buffered.add(event);
        }
      },
      onDone: () {
        for (final pending in _waiting) {
          pending.completeError(
            PermanentFailure('Kokoro process ended unexpectedly.'),
          );
        }
        _waiting.clear();
        _closed = true;
      },
    );
  }

  late final StreamSubscription<T> _subscription;
  final _buffered = <T>[];
  final _waiting = <Completer<T>>[];
  bool _closed = false;

  Future<T> get next {
    if (_buffered.isNotEmpty) return Future.value(_buffered.removeAt(0));
    if (_closed) {
      return Future.error(
        PermanentFailure('Kokoro process is no longer running.'),
      );
    }
    final completer = Completer<T>();
    _waiting.add(completer);
    return completer.future;
  }

  Future<void> cancel() => _subscription.cancel();
}
