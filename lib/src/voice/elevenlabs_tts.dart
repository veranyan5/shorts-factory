import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/env.dart';
import '../core/retry.dart';
import '../render/ffmpeg.dart';
import 'tts_provider.dart';

/// Neural text-to-speech via the ElevenLabs API.
///
/// This is the only backend here that reads like a person rather than a
/// speech synthesizer. It is also the only paid one: the free tier covers
/// roughly 10,000 characters a month, which is about ten 25-second scripts.
class ElevenLabsTts implements TtsProvider {
  ElevenLabsTts({
    required this.apiKey,
    required this.voiceId,
    required this.voiceName,
    required this.modelId,
    required Ffmpeg ffmpeg,
    http.Client? httpClient,
  })  : _ffmpeg = ffmpeg,
        _http = httpClient ?? http.Client();

  final String apiKey;
  final String voiceId;
  final String voiceName;
  final String modelId;
  final Ffmpeg _ffmpeg;
  final http.Client _http;

  /// Characters sent so far — the free tier is billed per character.
  int charactersUsed = 0;

  static const _endpoint = 'https://api.elevenlabs.io/v1/text-to-speech';

  /// Default voices, so the config can name one without anybody hunting for
  /// a 20-character id.
  ///
  /// These are ElevenLabs' *default* voices, verified to work on the free
  /// tier. Older well-known ids — Rachel, Aria, Charlotte — are now
  /// **library** voices and answer 402 for free accounts, which is why they
  /// are deliberately absent.
  static const knownVoices = <String, String>{
    'sarah': 'EXAVITQu4vr4xnSDxMaL', // female, warm, US
    'laura': 'FGY2WhTYpPnrIDTdsKH5', // female, upbeat, US
    'alice': 'Xb7hH8MSUJpSbSDYk0k2', // female, confident, UK
    'matilda': 'XrExE9yKIg1WjnnlVkGX', // female, friendly, US
    'jessica': 'cgSgspJ2msm6clMCkdW9', // female, expressive, US
    'lily': 'pFZP5JQG7iQjIQuC4Bku', // female, warm, UK
    'brian': 'nPczCjzI2devNBz1zQrb', // male, deep narrator, US
    'george': 'JBFqnCBsd6RMkjVDRZzb', // male, warm narrator, UK
    'will': 'bIHbv24MWmeRgasZH58o', // male, friendly, US
    'chris': 'iP95p4xoKVk53GoZ742B', // male, casual, US
    'daniel': 'onwK4e9ZLuTAKqWW03F9', // male, authoritative, UK
  };

  /// Resolves a config value that may be either a friendly name or a raw id.
  static String resolveVoiceId(String nameOrId) =>
      knownVoices[nameOrId.trim().toLowerCase()] ?? nameOrId.trim();

  @override
  String get displayName => 'ElevenLabs ($voiceName, $modelId)';

  @override
  bool get isPaid => true;

  @override
  String get fileExtension => 'mp3';

  /// ElevenLabs reads at a deliberate, narration-like pace — slower than a
  /// system voice at its default rate.
  @override
  double get wordsPerSecond => 150 / 60;

  @override
  Future<void> ensureReady() async {
    if (apiKey.isEmpty) {
      throw MissingEnvKeyException(
        'ELEVENLABS_API_KEY',
        'get one at https://elevenlabs.io (free tier available)',
      );
    }

    // Cheapest possible authentication check: reads the subscription, costs
    // no characters, and fails before any scene is synthesized.
    final http.Response response;
    try {
      response = await _http.get(
        Uri.parse('https://api.elevenlabs.io/v1/user/subscription'),
        headers: {'xi-api-key': apiKey},
      );
    } on SocketException catch (e) {
      throw TransientFailure('ElevenLabs unreachable: ${e.message}');
    }

    // A scoped key may lack `user_read` while still being allowed to
    // synthesize speech. That answers 401 with status "missing_permissions",
    // which proves the key authenticates — exactly what we wanted to know.
    if (response.statusCode == 401) {
      if (response.body.contains('missing_permissions')) return;
      throw PermanentFailure(
        'ElevenLabs rejected the API key. Check ELEVENLABS_API_KEY in .env.',
      );
    }
    if (response.statusCode != 200) {
      throw PermanentFailure(
        'ElevenLabs returned ${response.statusCode}: ${response.body}',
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

    final uri = Uri.parse('$_endpoint/$voiceId');
    final http.Response response;
    try {
      response = await _http.post(
        uri,
        headers: {
          'xi-api-key': apiKey,
          'Content-Type': 'application/json',
          'Accept': 'audio/mpeg',
        },
        body: '{"text":${_jsonString(text)},'
            '"model_id":${_jsonString(modelId)},'
            '"voice_settings":{"stability":0.5,"similarity_boost":0.75,'
            '"style":0.0,"use_speaker_boost":true}}',
      );
    } on SocketException catch (e) {
      throw TransientFailure('ElevenLabs request failed: ${e.message}');
    }

    if (response.statusCode == 429) {
      throw TransientFailure('ElevenLabs rate limit reached (429).');
    }
    if (response.statusCode == 401) {
      throw PermanentFailure('ElevenLabs rejected the API key.');
    }
    if (response.statusCode == 402) {
      throw PermanentFailure(
        'ElevenLabs: this voice needs a paid plan. Free accounts can only '
        'use default voices — try one of: '
        '${knownVoices.keys.join(", ")}. Body: ${response.body}',
      );
    }
    if (response.statusCode == 422) {
      throw PermanentFailure(
        'ElevenLabs rejected the request (422) — usually an unknown voice id '
        'or model. Body: ${response.body}',
      );
    }
    if (response.statusCode >= 500) {
      throw TransientFailure('ElevenLabs returned ${response.statusCode}.');
    }
    if (response.statusCode != 200) {
      throw PermanentFailure(
        'ElevenLabs returned ${response.statusCode}: ${response.body}',
      );
    }

    File(outputPath).writeAsBytesSync(response.bodyBytes);
    charactersUsed += text.length;

    return VoiceClip(
      index: index,
      path: outputPath,
      seconds: await _ffmpeg.probeDuration(outputPath),
      text: text,
    );
  }

  /// Minimal JSON string escaping — narration routinely contains quotes and
  /// apostrophes, and a hand-built body must survive them.
  static String _jsonString(String value) {
    final escaped = value
        .replaceAll(r'\', r'\\')
        .replaceAll('"', r'\"')
        .replaceAll('\n', r'\n')
        .replaceAll('\r', r'\r')
        .replaceAll('\t', r'\t');
    return '"$escaped"';
  }

  @override
  void close() => _http.close();
}
