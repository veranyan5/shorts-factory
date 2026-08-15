import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/env.dart';
import '../core/retry.dart';
import 'llm_provider.dart';

/// Anthropic Messages API over raw HTTP (there is no official Dart SDK).
///
/// Uses structured outputs (`output_config.format`) so the reply is guaranteed
/// to parse against our schema — no regex scraping, no "please answer in JSON".
class ClaudeProvider implements LlmProvider {
  ClaudeProvider({
    required this.model,
    required this.effort,
    required this.timeout,
    required Env env,
    http.Client? httpClient,
  })  : _env = env,
        _http = httpClient ?? http.Client();

  final String model;
  final String effort;
  final Duration timeout;
  final Env _env;
  final http.Client _http;

  static const _endpoint = 'https://api.anthropic.com/v1/messages';
  static const _apiVersion = '2023-06-01';

  /// List price per million tokens, {input, output}. Used for cost estimates.
  static const _pricing = <String, (double, double)>{
    'claude-opus-5': (5.0, 25.0),
    'claude-opus-4-8': (5.0, 25.0),
    'claude-sonnet-5': (3.0, 15.0),
    'claude-sonnet-4-6': (3.0, 15.0),
    'claude-haiku-4-5': (1.0, 5.0),
    'claude-fable-5': (10.0, 50.0),
  };

  /// Whether this model accepts the `effort` control.
  ///
  /// The Haiku line rejects it with a 400, so sending it anyway turns the
  /// cheapest model in the range into one that cannot be used at all — which
  /// matters because it is the natural choice for the fact checker.
  static bool supportsEffort(String model) => !model.contains('haiku');

  @override
  String get id => 'claude';

  @override
  String get displayName => 'Claude ($model)';

  @override
  bool get isPaid => true;

  @override
  Future<void> ensureReady() async {
    _env.require(
      'ANTHROPIC_API_KEY',
      hint: 'create a key at https://console.anthropic.com/settings/keys, '
          'then put it in .env — or set llm.provider to "ollama"/"mock" '
          'in config/config.yaml to run for free.',
    );
  }

  @override
  Future<LlmResult> generateJson(LlmRequest request) async {
    final apiKey = _env.require('ANTHROPIC_API_KEY', hint: 'see .env.example');

    final body = <String, dynamic>{
      'model': model,
      'max_tokens': request.maxTokens,
      'system': request.system,
      'output_config': {
        if (supportsEffort(model)) 'effort': effort,
        'format': {'type': 'json_schema', 'schema': request.jsonSchema},
      },
      'messages': [
        {'role': 'user', 'content': request.prompt},
      ],
    };

    late http.Response response;
    try {
      response = await _http
          .post(
            Uri.parse(_endpoint),
            headers: {
              'content-type': 'application/json',
              'x-api-key': apiKey,
              'anthropic-version': _apiVersion,
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
    } on SocketException catch (e) {
      throw TransientFailure('network unreachable: ${e.message}');
    } on http.ClientException catch (e) {
      throw TransientFailure('http client error: ${e.message}');
    } on Exception catch (e) {
      // Covers TimeoutException and anything else the client surfaces.
      throw TransientFailure('request failed: $e');
    }

    _throwForStatus(response);

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw TransientFailure('unexpected response shape from Claude');
    }

    // Safety classifiers can decline with HTTP 200 — check before reading text.
    final stopReason = decoded['stop_reason']?.toString();
    if (stopReason == 'refusal') {
      final category =
          (decoded['stop_details'] as Map?)?['category']?.toString() ??
              'unspecified';
      throw PermanentFailure(
        'Claude declined this request (category: $category). '
        'Try rephrasing the topic in config.yaml.',
      );
    }
    if (stopReason == 'max_tokens') {
      throw TransientFailure(
        'response hit max_tokens (${request.maxTokens}) and was truncated; '
        'lower ideas.batch_size or raise llm.max_tokens',
      );
    }

    final text = _firstTextBlock(decoded);
    if (text == null) {
      throw TransientFailure('Claude returned no text content');
    }

    final Object? parsed;
    try {
      parsed = jsonDecode(text);
    } on FormatException catch (e) {
      throw TransientFailure('reply was not valid JSON: ${e.message}');
    }
    if (parsed is! Map<String, dynamic>) {
      throw TransientFailure('reply JSON was not an object');
    }

    return LlmResult(json: parsed, usage: _usageFrom(decoded));
  }

  void _throwForStatus(http.Response response) {
    final status = response.statusCode;
    if (status >= 200 && status < 300) return;

    final message = _errorMessage(response.body);

    if (status == 401 || status == 403) {
      throw PermanentFailure(
        'Claude rejected the API key ($status): $message. '
        'Check ANTHROPIC_API_KEY in .env.',
      );
    }
    if (status == 404) {
      throw PermanentFailure(
        'Model "$model" not found ($status): $message. '
        'Check llm.claude_model in config.yaml.',
      );
    }
    if (status == 400) {
      throw PermanentFailure('Claude rejected the request (400): $message');
    }
    if (status == 429 || status >= 500) {
      final retryAfterHeader = response.headers['retry-after'];
      final seconds = int.tryParse(retryAfterHeader ?? '');
      throw TransientFailure(
        'Claude returned $status: $message',
        retryAfter: seconds == null ? null : Duration(seconds: seconds),
      );
    }
    throw PermanentFailure('Claude returned $status: $message');
  }

  static String _errorMessage(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['error'] is Map) {
        return (decoded['error'] as Map)['message']?.toString() ?? body;
      }
    } on FormatException {
      // Fall through to the raw body.
    }
    return body.length > 300 ? '${body.substring(0, 300)}…' : body;
  }

  static String? _firstTextBlock(Map<String, dynamic> response) {
    final content = response['content'];
    if (content is! List) return null;
    for (final block in content) {
      if (block is Map && block['type'] == 'text') {
        return block['text']?.toString();
      }
    }
    return null;
  }

  LlmUsage _usageFrom(Map<String, dynamic> response) {
    final usage = response['usage'];
    if (usage is! Map) return const LlmUsage();

    final input = (usage['input_tokens'] as num?)?.toInt() ?? 0;
    final output = (usage['output_tokens'] as num?)?.toInt() ?? 0;
    final price = _pricing[model];

    final cost = price == null
        ? 0.0
        : (input / 1000000) * price.$1 + (output / 1000000) * price.$2;

    return LlmUsage(inputTokens: input, outputTokens: output, costUsd: cost);
  }

  @override
  void close() => _http.close();
}
