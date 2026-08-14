/// Contract every language-model backend implements.
///
/// The rest of the app only ever sees this interface, so swapping Claude for a
/// local model — or adding a new vendor later — touches nothing downstream.
abstract class LlmProvider {
  /// Value used in config.yaml (`llm.provider`).
  String get id;

  /// Shown in the startup banner, e.g. "Claude (claude-opus-5)".
  String get displayName;

  /// Drives the FREE/PAID label in the banner and cost reporting.
  bool get isPaid;

  /// Fails fast with a readable message when a key or local service is
  /// missing, before any work is done.
  Future<void> ensureReady();

  /// Returns a JSON object matching [LlmRequest.jsonSchema].
  ///
  /// Implementations must throw [TransientFailure] for retryable problems and
  /// [PermanentFailure] for everything else.
  Future<LlmResult> generateJson(LlmRequest request);

  void close();
}

class LlmRequest {
  LlmRequest({
    required this.system,
    required this.prompt,
    required this.jsonSchema,
    required this.maxTokens,
  });

  final String system;
  final String prompt;

  /// JSON Schema the reply must conform to. Note the API's schema subset:
  /// no `minItems`/`maxItems`/`minLength`, and every object needs
  /// `additionalProperties: false` plus a complete `required` list.
  final Map<String, dynamic> jsonSchema;

  final int maxTokens;
}

class LlmResult {
  LlmResult({required this.json, required this.usage});

  final Map<String, dynamic> json;
  final LlmUsage usage;
}

class LlmUsage {
  const LlmUsage({
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.costUsd = 0,
  });

  final int inputTokens;
  final int outputTokens;

  /// Estimated, based on published per-model list prices. 0 for free providers.
  final double costUsd;

  LlmUsage operator +(LlmUsage other) => LlmUsage(
        inputTokens: inputTokens + other.inputTokens,
        outputTokens: outputTokens + other.outputTokens,
        costUsd: costUsd + other.costUsd,
      );

  @override
  String toString() => '$inputTokens in / $outputTokens out'
      '${costUsd > 0 ? ' (~\$${costUsd.toStringAsFixed(3)})' : ''}';
}
