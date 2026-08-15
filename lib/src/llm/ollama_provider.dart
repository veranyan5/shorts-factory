import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/json_io.dart';
import '../core/retry.dart';
import 'llm_provider.dart';

/// Local model via Ollama — the fully free path.
///
/// Quality is well below Claude for creative scoring, but it costs nothing and
/// keeps the whole pipeline runnable offline.
class OllamaProvider implements LlmProvider {
  OllamaProvider({
    required this.model,
    required this.host,
    required this.timeout,
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client();

  final String model;
  final String host;
  final Duration timeout;
  final http.Client _http;

  /// Room for the system prompt, the schema and the request on top of the
  /// answer itself.
  static const _promptHeadroom = 4096;

  @override
  String get id => 'ollama';

  @override
  String get displayName => 'Ollama ($model, local)';

  @override
  bool get isPaid => false;

  @override
  Future<void> ensureReady() async {
    try {
      final response = await _http
          .get(Uri.parse('$host/api/tags'))
          .timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) {
        throw PermanentFailure(
          'Ollama at $host answered ${response.statusCode}. Is it running?',
        );
      }
      if (!response.body.contains(model)) {
        throw PermanentFailure(
          'Model "$model" is not pulled. Run: ollama pull $model',
        );
      }
    } on SocketException {
      throw PermanentFailure(
        'Cannot reach Ollama at $host. Start it with `ollama serve`, '
        'or install it with `brew install ollama`.',
      );
    }
  }

  @override
  Future<LlmResult> generateJson(LlmRequest request) async {
    final body = <String, dynamic>{
      'model': model,
      'stream': false,
      // Ollama accepts a JSON Schema here and constrains decoding to it.
      'format': request.jsonSchema,
      'options': {
        'num_predict': request.maxTokens,
        // Ollama defaults to a 4096-token window regardless of what is asked
        // of it. A longer answer than the window holds is truncated in
        // silence, which surfaces as half a JSON document rather than as an
        // error — so the window is stated per request instead of being left
        // to however the server happened to be started.
        'num_ctx': request.maxTokens + _promptHeadroom,
      },
      'messages': [
        {'role': 'system', 'content': request.system},
        {'role': 'user', 'content': request.prompt},
      ],
    };

    late http.Response response;
    try {
      response = await _http
          .post(
            Uri.parse('$host/api/chat'),
            headers: {'content-type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(timeout);
    } on SocketException catch (e) {
      throw TransientFailure('cannot reach Ollama: ${e.message}');
    } on Exception catch (e) {
      throw TransientFailure('Ollama request failed: $e');
    }

    if (response.statusCode != 200) {
      throw TransientFailure(
        'Ollama returned ${response.statusCode}: ${response.body}',
      );
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map || decoded['message'] is! Map) {
      throw TransientFailure('unexpected response shape from Ollama');
    }

    final text = (decoded['message'] as Map)['content']?.toString() ?? '';
    // Smaller models still wrap JSON in prose sometimes despite `format`.
    final jsonText = extractJsonObject(text) ?? text;

    final Object? parsed;
    try {
      parsed = jsonDecode(jsonText);
    } on FormatException catch (e) {
      throw TransientFailure('reply was not valid JSON: ${e.message}');
    }
    if (parsed is! Map<String, dynamic>) {
      throw TransientFailure('reply JSON was not an object');
    }

    return LlmResult(
      json: parsed,
      usage: LlmUsage(
        inputTokens: (decoded['prompt_eval_count'] as num?)?.toInt() ?? 0,
        outputTokens: (decoded['eval_count'] as num?)?.toInt() ?? 0,
      ),
    );
  }

  @override
  void close() => _http.close();
}
