import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/env.dart';
import '../core/retry.dart';
import 'llm_provider.dart';

/// Google's Gemini, over the AI Studio endpoint.
///
/// Here for one reason: it is the cheapest hosted model that can still hold
/// this pipeline's constraints. Flash Lite runs roughly eight times cheaper
/// per input token than the smallest Claude, and has a free daily allowance
/// on top — which matters when scripts are the only paid step left.
class GeminiProvider implements LlmProvider {
  GeminiProvider({
    required this.model,
    required this.timeout,
    required Env env,
    http.Client? httpClient,
  })  : _env = env,
        _http = httpClient ?? http.Client();

  final String model;
  final Duration timeout;
  final Env _env;
  final http.Client _http;

  static const _endpoint =
      'https://generativelanguage.googleapis.com/v1beta/models';

  /// List price per million tokens, {input, output}, for cost estimates.
  static const _pricing = <String, (double, double)>{
    'gemini-3.1-flash-lite': (0.125, 0.75),
    'gemini-2.5-flash-lite': (0.10, 0.40),
    'gemini-2.5-flash': (0.30, 2.50),
  };

  @override
  String get id => 'gemini';

  @override
  String get displayName => 'Gemini ($model)';

  @override
  bool get isPaid => true;

  @override
  Future<void> ensureReady() async {
    _env.require(
      'GEMINI_API_KEY',
      hint: 'get one at https://aistudio.google.com/apikey',
    );
  }

  @override
  Future<LlmResult> generateJson(LlmRequest request) async {
    final key = _env.require(
      'GEMINI_API_KEY',
      hint: 'get one at https://aistudio.google.com/apikey',
    );

    final uri = Uri.parse('$_endpoint/$model:generateContent?key=$key');
    final body = jsonEncode({
      'systemInstruction': {
        'parts': [
          {'text': request.system},
        ],
      },
      'contents': [
        {
          'parts': [
            {'text': request.prompt},
          ],
        },
      ],
      'generationConfig': {
        'responseMimeType': 'application/json',
        'responseSchema': toGeminiSchema(request.jsonSchema),
        'maxOutputTokens': request.maxTokens,
      },
    });

    final http.Response response;
    try {
      response = await _http
          .post(uri, headers: {'content-type': 'application/json'}, body: body)
          .timeout(timeout);
    } on SocketException catch (e) {
      throw TransientFailure('Gemini unreachable: ${e.message}');
    } on Exception catch (e) {
      throw TransientFailure('Gemini request failed: $e');
    }

    if (response.statusCode == 429) {
      throw TransientFailure('Gemini rate limit reached (429).');
    }
    if (response.statusCode >= 500) {
      throw TransientFailure('Gemini returned ${response.statusCode}.');
    }
    if (response.statusCode != 200) {
      throw PermanentFailure(
        'Gemini refused the request (${response.statusCode}): '
        '${response.body}',
      );
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw TransientFailure('Gemini returned an unreadable body.');
    }

    final text = _textFrom(decoded);
    if (text == null || text.trim().isEmpty) {
      // An empty answer is usually a safety stop or a truncation, and both
      // are worth one more attempt with the same prompt.
      throw TransientFailure(
        'Gemini returned no content (${_finishReason(decoded) ?? "no reason"}).',
      );
    }

    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException catch (e) {
      throw TransientFailure('Gemini returned invalid JSON: ${e.message}');
    }
    if (json is! Map<String, dynamic>) {
      throw TransientFailure('Gemini returned JSON that is not an object.');
    }

    return LlmResult(json: json, usage: _usageFrom(decoded));
  }

  static String? _textFrom(Map<String, dynamic> body) {
    final candidates = body['candidates'];
    if (candidates is! List || candidates.isEmpty) return null;

    final content = (candidates.first as Map?)?['content'];
    final parts = (content as Map?)?['parts'];
    if (parts is! List || parts.isEmpty) return null;

    final buffer = StringBuffer();
    for (final part in parts.whereType<Map<String, dynamic>>()) {
      final text = part['text'];
      if (text is String) buffer.write(text);
    }
    return buffer.toString();
  }

  static String? _finishReason(Map<String, dynamic> body) {
    final candidates = body['candidates'];
    if (candidates is! List || candidates.isEmpty) return null;
    return (candidates.first as Map?)?['finishReason']?.toString();
  }

  LlmUsage _usageFrom(Map<String, dynamic> body) {
    final meta = body['usageMetadata'];
    if (meta is! Map) return const LlmUsage();

    final input = (meta['promptTokenCount'] as num?)?.toInt() ?? 0;
    final output = (meta['candidatesTokenCount'] as num?)?.toInt() ?? 0;
    final price = _pricing[model];

    return LlmUsage(
      inputTokens: input,
      outputTokens: output,
      costUsd: price == null
          ? 0
          : input / 1e6 * price.$1 + output / 1e6 * price.$2,
    );
  }

  /// Rewrites a schema into the subset Gemini accepts.
  ///
  /// The schemas in this project carry `additionalProperties: false` because
  /// Anthropic requires it. Gemini's schema dialect has no such keyword and
  /// rejects the request outright, so it is stripped — along with anything
  /// else it does not know — rather than kept and hoped for.
  static Object? toGeminiSchema(Object? node) {
    if (node is List) return node.map(toGeminiSchema).toList();
    if (node is! Map) return node;

    const understood = {
      'type',
      'properties',
      'items',
      'required',
      'enum',
      'description',
      'nullable',
    };

    final result = <String, Object?>{};
    for (final entry in node.entries) {
      final key = entry.key.toString();
      if (!understood.contains(key)) continue;

      // Inside `properties` the keys are field names, not schema keywords.
      // Filtering them the same way empties the schema — which validates,
      // and constrains nothing.
      if (key == 'properties' && entry.value is Map) {
        result[key] = {
          for (final field in (entry.value as Map).entries)
            field.key.toString(): toGeminiSchema(field.value),
        };
        continue;
      }

      result[key] = toGeminiSchema(entry.value);
    }
    return result;
  }

  @override
  void close() => _http.close();
}
