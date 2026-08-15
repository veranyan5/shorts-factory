import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// Captures the request body instead of reaching a real server.
class _Capturing extends http.BaseClient {
  Map<String, dynamic>? body;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    body = jsonDecode((request as http.Request).body) as Map<String, dynamic>;

    const reply = {
      'message': {'content': '{"ok": true}'},
      'prompt_eval_count': 1,
      'eval_count': 1,
    };

    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(reply))),
      200,
    );
  }
}

void main() {
  test('asks for a context window big enough for the answer', () async {
    // Ollama picks a 4096-token window by default. Asking it for a longer
    // answer than the window can hold truncates silently, which shows up as
    // half a JSON document rather than as an error.
    final client = _Capturing();
    final provider = OllamaProvider(
      model: 'gemma3:12b',
      host: 'http://localhost:11434',
      timeout: const Duration(seconds: 5),
      httpClient: client,
    );

    await provider.generateJson(LlmRequest(
      system: 'system',
      prompt: 'prompt',
      jsonSchema: const {'type': 'object'},
      maxTokens: 8000,
    ));

    final options = client.body!['options'] as Map<String, dynamic>;
    expect(options['num_predict'], 8000);
    expect(options['num_ctx'], greaterThan(8000),
        reason: 'the window must hold the prompt as well as the answer');
  });

  test('still constrains decoding to the schema', () async {
    final client = _Capturing();
    final provider = OllamaProvider(
      model: 'gemma3:12b',
      host: 'http://localhost:11434',
      timeout: const Duration(seconds: 5),
      httpClient: client,
    );

    await provider.generateJson(LlmRequest(
      system: 'system',
      prompt: 'prompt',
      jsonSchema: const {'type': 'object', 'required': <String>[]},
      maxTokens: 100,
    ));

    expect(client.body!['format'], isNotNull);
  });
}
