import '../config/app_config.dart';
import '../core/logger.dart';
import '../core/retry.dart';
import '../facts/fact_checker.dart';
import '../facts/fact_report.dart';
import '../llm/llm_provider.dart';
import '../models/idea.dart';
import '../models/script.dart';
import 'script_prompts.dart';
import 'script_validator.dart';

/// An idea that produced no usable script. Recorded in the output so a
/// missing script is visible rather than silently absent.
class SkippedIdea {
  SkippedIdea({
    required this.ideaId,
    required this.title,
    required this.reasons,
  });

  final int ideaId;
  final String title;
  final List<String> reasons;

  Map<String, dynamic> toJson() => {
        'idea_id': ideaId,
        'title': title,
        'reasons': reasons,
      };
}

class ScriptGenerationResult {
  ScriptGenerationResult({
    required this.scripts,
    required this.skipped,
    required this.usage,
  });

  final List<Script> scripts;
  final List<SkippedIdea> skipped;
  final LlmUsage usage;
}

/// Turns selected ideas into validated scripts, one API call per idea.
///
/// A script that fails validation is regenerated once with the specific
/// problems fed back. Validation failures are prompt problems, not transient
/// network problems, so a third identical attempt would only cost money —
/// network-level retries stay the responsibility of [withRetry].
class ScriptGenerator {
  ScriptGenerator({
    required this.config,
    required this.llm,
    required this.log,
    this.factChecker,
  });

  final AppConfig config;
  final LlmProvider llm;
  final Logger log;

  /// How many times one idea is attempted before it is given up on.
  ///
  /// Three rather than two because the constraints compound: a first attempt
  /// rejected for a missing closing question comes back with the question and
  /// a broken scene split, since rewriting disturbs the verbatim coverage
  /// rule. The third attempt is where both land together, and on a cheap
  /// model it costs almost nothing to find out.
  static const maxAttempts = 3;

  /// Judges the finished narration. Deliberately a separate object with its
  /// own provider: a model checking its own work defends it. Null switches
  /// fact checking off.
  final FactChecker? factChecker;

  Future<ScriptGenerationResult> generate(List<Idea> ideas) async {
    final validator = ScriptValidator(
      scripts: config.scripts,
      video: config.video,
    );

    final scripts = <Script>[];
    final skipped = <SkippedIdea>[];
    var usage = const LlmUsage();

    for (var i = 0; i < ideas.length; i++) {
      final idea = ideas[i];
      log.info('Script ${i + 1}/${ideas.length} — "${idea.title}"');

      final basePrompt = ScriptPrompts.forIdea(
        idea: idea,
        // Its own field when the batch is spread across several. The batch
        // topic is then a list of ten fields, and handing that to a writer
        // working on one of them is an invitation to drag the other nine in.
        topic: idea.field.isEmpty ? config.topic : idea.field,
        durationSeconds: config.video.durationSeconds,
        scripts: config.scripts,
      );

      var prompt = basePrompt;
      List<String> problems = const [];
      Script? accepted;

      for (var attempt = 1; attempt <= maxAttempts; attempt++) {
        final LlmResult result;
        try {
          result = await withRetry(
            () => llm.generateJson(
              LlmRequest(
                system: ScriptPrompts.system(
                  language: config.language,
                  durationSeconds: config.video.durationSeconds,
                  audience: config.audience,
                  callToAction: config.scripts.callToAction,
                ),
                prompt: prompt,
                jsonSchema: ScriptPrompts.schema(),
                maxTokens: config.llm.maxTokens,
              ),
            ),
            maxAttempts: config.network.retryCount,
            log: log,
            label: 'script for idea ${idea.id}',
          );
        } on PermanentFailure catch (e) {
          problems = ['request failed: ${e.message}'];
          log.error('Idea ${idea.id}: ${e.message}');
          if (_isFatal(e.message)) {
            log.error('This error will repeat for every idea — stopping.');
            skipped.add(SkippedIdea(
              ideaId: idea.id,
              title: idea.title,
              reasons: problems,
            ));
            return ScriptGenerationResult(
              scripts: scripts,
              skipped: skipped,
              usage: usage,
            );
          }
          break;
        }

        usage = usage + result.usage;

        final candidate = _buildScript(
          json: result.json,
          idea: idea,
          // The idea's own number, so an id means the same script whatever
          // else the run generates or skips.
          id: idea.id,
        );

        if (candidate == null) {
          problems = ['response did not contain a usable narration or scenes'];
        } else {
          problems = validator.validate(candidate);
          if (problems.isEmpty) {
            // Structure is sound; now ask whether any of it is true. This runs
            // last because there is no point checking the facts of a script
            // that is about to be thrown out for a broken scene split.
            final report = await _checkFacts(candidate);

            // A contradiction is worth one rewrite. Doubt is not: plenty of
            // true statements cannot be confirmed, and rewriting would not
            // make them more confirmable — it would just churn every script.
            if (report != null && report.needsRewrite && attempt == 1) {
              problems = report.problems;
            } else {
              accepted = candidate.copyWith(
                concerns: report?.concerns
                    .map((c) => '${c.status.name}: ${c.claim} — ${c.reason}')
                    .toList(),
              );
              break;
            }
          }
        }

        if (attempt < maxAttempts) {
          log.warn('Idea ${idea.id} attempt $attempt rejected: '
              '${problems.join("; ")}');
          prompt = ScriptPrompts.correction(
            previousPrompt: basePrompt,
            problems: problems,
          );
        }
      }

      if (accepted != null) {
        scripts.add(accepted);
        log.debug('Idea ${idea.id} accepted '
            '(${accepted.scenes.length} scenes, '
            '${accepted.estimatedSeconds.toStringAsFixed(1)}s)');
      } else {
        log.warn('Idea ${idea.id} skipped: ${problems.join("; ")}');
        skipped.add(SkippedIdea(
          ideaId: idea.id,
          title: idea.title,
          reasons: problems,
        ));
      }
    }

    return ScriptGenerationResult(
      scripts: scripts,
      skipped: skipped,
      usage: usage,
    );
  }

  /// Returns null when fact checking is switched off entirely.
  Future<FactReport?> _checkFacts(Script candidate) async {
    final checker = factChecker;
    if (checker == null) return null;

    final report = await checker.check(candidate);
    if (!report.checked) {
      // Distinguished from a clean pass on purpose: nothing was verified, and
      // saying so is more useful than implying the script was cleared.
      log.warn('Idea ${candidate.ideaId}: fact check produced no verdict.');
    }
    return report;
  }

  Script? _buildScript({
    required Map<String, dynamic> json,
    required Idea idea,
    required int id,
  }) {
    final narration = json['narration']?.toString().trim() ?? '';
    final rawScenes = json['scenes'];
    if (narration.isEmpty || rawScenes is! List || rawScenes.isEmpty) {
      return null;
    }

    final scenes = <Scene>[];
    for (final node in rawScenes) {
      final scene = Scene.tryParse(node, index: scenes.length);
      if (scene != null) scenes.add(scene);
    }
    if (scenes.isEmpty) return null;

    return Script(
      id: id,
      ideaId: idea.id,
      title: idea.title,
      narration: narration,
      scenes: scenes,
    ).withDerivedTimings(config.scripts.wordsPerSecond);
  }

  static bool _isFatal(String message) {
    final lower = message.toLowerCase();
    return lower.contains('api key') ||
        lower.contains('not found') ||
        lower.contains('rejected the request');
  }
}
