import '../core/logger.dart';
import '../core/retry.dart';
import '../llm/llm_provider.dart';
import '../models/script.dart';
import 'fact_check_prompts.dart';
import 'fact_report.dart';

/// Judges the factual claims in a finished narration.
///
/// Meant to be given a *different* model from the one that wrote the script.
/// A model asked to check its own work defends it: the same gap in knowledge
/// that produced the invented detail also makes it look correct on review.
///
/// This is a safety net, not a gate. A checker that is down, out of credit or
/// answering nonsense must not be able to stop a batch — it reports that
/// nothing was checked, and the run carries on with that stated plainly.
class FactChecker {
  FactChecker({
    required this.llm,
    required this.log,
    this.maxTokens = 4000,
  });

  final LlmProvider llm;
  final Logger log;
  final int maxTokens;

  /// Total tokens spent checking, for the run summary.
  LlmUsage usage = const LlmUsage();

  Future<FactReport> check(Script script) async {
    final LlmResult result;
    try {
      result = await llm.generateJson(
        LlmRequest(
          system: FactCheckPrompts.system(),
          prompt: FactCheckPrompts.forNarration(script.narration),
          jsonSchema: FactCheckPrompts.schema(),
          maxTokens: maxTokens,
        ),
      );
    } on TransientFailure catch (e) {
      log.warn('Fact check for #${script.id} failed: ${e.message}');
      return FactReport(scriptId: script.id, verdicts: const []);
    } on PermanentFailure catch (e) {
      log.warn('Fact check for #${script.id} failed: ${e.message}');
      return FactReport(scriptId: script.id, verdicts: const []);
    }

    usage = usage + result.usage;

    final claims = result.json['claims'];
    if (claims is! List) {
      log.warn('Fact check for #${script.id} returned no usable claims.');
      return FactReport(scriptId: script.id, verdicts: const []);
    }

    return FactReport(
      scriptId: script.id,
      verdicts: claims
          .whereType<Map<String, dynamic>>()
          .map(ClaimVerdict.fromJson)
          .where((v) => v.claim.isNotEmpty)
          .toList(),
    );
  }
}
