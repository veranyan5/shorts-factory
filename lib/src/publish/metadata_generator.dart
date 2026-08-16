import '../config/app_config.dart';
import '../core/logger.dart';
import '../core/retry.dart';
import '../llm/llm_provider.dart';
import '../models/script.dart';
import '../models/youtube_metadata.dart';

class MetadataResult {
  MetadataResult({required this.metadata, required this.usage});

  final List<YoutubeMetadata> metadata;
  final LlmUsage usage;
}

/// Writes the title, description and hashtags each short is published with.
///
/// This runs from the finished script rather than from the idea, because the
/// title has to promise exactly what the narration delivers — a title written
/// from the idea alone drifts, and a Short whose first line contradicts its
/// title loses the viewer in the two seconds that matter.
class MetadataGenerator {
  MetadataGenerator({
    required this.config,
    required this.llm,
    required this.log,
  });

  final AppConfig config;
  final LlmProvider llm;
  final Logger log;

  Future<MetadataResult> generate(List<Script> scripts) async {
    final results = <YoutubeMetadata>[];
    var usage = const LlmUsage();

    for (var i = 0; i < scripts.length; i++) {
      final script = scripts[i];
      log.info('Metadata ${i + 1}/${scripts.length} — "${script.title}"');

      var prompt = _promptFor(script);
      YoutubeMetadata? accepted;
      List<String> problems = const [];

      // Same shape as the script stage: one corrective retry with the
      // specific complaints attached. Garbled text is a generation problem,
      // not a network one, so a blind third attempt would only cost money.
      for (var attempt = 1; attempt <= 2; attempt++) {
        final LlmResult result;
        try {
          result = await withRetry(
            () => llm.generateJson(LlmRequest(
              system: _system(config.audience),
              prompt: prompt,
              jsonSchema: schema(),
              maxTokens: 1500,
            )),
            maxAttempts: config.network.retryCount,
            log: log,
            label: 'metadata for script ${script.id}',
          );
        } on PermanentFailure catch (e) {
          log.error('Script ${script.id}: ${e.message}');
          break;
        }

        usage = usage + result.usage;

        final candidate = YoutubeMetadata(
          scriptId: script.id,
          title: result.json['title']?.toString().trim() ?? '',
          description: result.json['description']?.toString().trim() ?? '',
          hashtags: (result.json['hashtags'] as List?)
                  ?.map((t) => t.toString().replaceAll('#', '').trim())
                  .where((t) => t.isNotEmpty)
                  .toList() ??
              const [],
        );

        problems = candidate.validate();
        if (problems.isEmpty) {
          accepted = candidate;
          break;
        }

        if (attempt == 1) {
          log.warn('Script ${script.id} attempt 1 rejected: '
              '${problems.join("; ")}');
          prompt = '${_promptFor(script)}\n'
              'Your previous attempt was rejected for these reasons:\n'
              '${problems.map((p) => "- $p").join("\n")}\n\n'
              'Write it again, fixing every point above. Use plain text only '
              'with no tabs or line breaks inside the title.';
        } else {
          // Keep it rather than lose the video, but make the defect visible.
          accepted = candidate;
          log.error('Script ${script.id} metadata still flawed: '
              '${problems.join("; ")}');
        }
      }

      if (accepted != null) results.add(accepted);
    }

    return MetadataResult(metadata: results, usage: usage);
  }

  static String _system(String audience) => '''
You write the title and description a short vertical video is published with.

The title is not a summary. It is the second hook: someone scrolling sees it
next to the first frame and decides in an instant. Make it specific and open
a curiosity gap the video actually closes.

Rules for the title:
- Under 70 characters. Shorter is better; it gets truncated in feeds.
- Promise only what the narration delivers. No bait the video does not pay off.
- No ALL CAPS, no "You won't believe".
- Do not put the answer in the title if the video's payoff is that answer.
- At most two emoji, and only where they say something the words do not —
  the subject, or the turn the video takes. A car short might end in a car; a
  warning might end in a warning sign. Two work when they carry two different
  things, not when the second decorates the first. Anything chosen because a
  title feels bare without it reads as a channel with nothing to say, so
  leaving them out is always a fair answer.

Rules for the description:
- First sentence carries the hook again — it is the only part shown before
  the viewer taps "more".
- Two to four sentences. Plain, factual, no keyword stuffing.
- Do not include hashtags in the description text; they are returned separately.

Rules for hashtags:
- Three to six, no '#' prefix, no spaces inside a tag.
- Mix one broad tag with specific ones. Include a "shorts" tag.

Write for $audience, in their spelling and idiom.''';

  String _promptFor(Script script) => '''
Working title: ${script.title}

Full narration as spoken in the video:
"${script.narration}"

Write the title, description and hashtags for this video.
''';

  /// Lengths are checked in Dart — the API's schema subset has no
  /// `maxLength`.
  static Map<String, dynamic> schema() => {
        'type': 'object',
        'properties': {
          'title': {'type': 'string'},
          'description': {'type': 'string'},
          'hashtags': {
            'type': 'array',
            'items': {'type': 'string'},
          },
        },
        'required': ['title', 'description', 'hashtags'],
        'additionalProperties': false,
      };
}
