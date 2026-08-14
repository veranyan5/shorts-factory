import '../config/app_config.dart';
import '../core/env.dart';
import '../core/paths.dart';
import '../render/ffmpeg.dart';
import 'elevenlabs_tts.dart';
import 'kokoro_tts.dart';
import 'say_tts.dart';
import 'tts_provider.dart';

/// Builds the voice backend named in config.yaml.
///
/// `say` is the safety net: it needs no key and no network, so a missing
/// ElevenLabs key degrades the voice instead of stopping the run.
TtsProvider createTtsProvider({
  required AppConfig config,
  required Env env,
  required Ffmpeg ffmpeg,
  required ProjectPaths paths,
}) {
  switch (config.voice.provider) {
    case 'elevenlabs':
      return ElevenLabsTts(
        apiKey: env['ELEVENLABS_API_KEY'] ?? '',
        voiceId: ElevenLabsTts.resolveVoiceId(config.voice.elevenlabsVoice),
        voiceName: config.voice.elevenlabsVoice,
        modelId: config.voice.elevenlabsModel,
        ffmpeg: ffmpeg,
      );
    case 'kokoro':
      return KokoroTts(
        ffmpeg: ffmpeg,
        pythonPath: paths.kokoroPython,
        bridgeScript: paths.kokoroBridge,
        venvPath: paths.kokoroVenv,
        voice: config.voice.kokoroVoice,
        speed: config.voice.kokoroSpeed,
      );
    case 'say':
    default:
      return SayTts(
        ffmpeg: ffmpeg,
        voice: config.voice.sayVoice,
        wordsPerMinute: config.voice.sayWordsPerMinute,
      );
  }
}
