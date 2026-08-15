import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// Captures the request body instead of reaching the network.
class _Capturing extends http.BaseClient {
  Map<String, dynamic>? body;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    body = jsonDecode((request as http.Request).body) as Map<String, dynamic>;

    const reply = {
      'content': [
        {
          'type': 'text',
          'text': '{"ok": true}',
        }
      ],
      'usage': {'input_tokens': 1, 'output_tokens': 1},
      'stop_reason': 'end_turn',
    };

    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(reply))),
      200,
    );
  }
}

/// Env only reads from a file, so give it one.
Env _env(Directory dir) {
  final file = File('${dir.path}/.env')
    ..writeAsStringSync('ANTHROPIC_API_KEY=test-key\n');
  return Env.load(file.path);
}

Future<Map<String, dynamic>> _bodyFor(String model, Directory dir) async {
  final client = _Capturing();
  final provider = ClaudeProvider(
    model: model,
    effort: 'low',
    timeout: const Duration(seconds: 5),
    env: _env(dir),
    httpClient: client,
  );

  await provider.generateJson(LlmRequest(
    system: 'system',
    prompt: 'prompt',
    jsonSchema: const {'type': 'object'},
    maxTokens: 100,
  ));

  return client.body!;
}

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('sf_claude'));
  tearDown(() => dir.deleteSync(recursive: true));

  group('the effort control', () {
    test('is sent for models that accept it', () async {
      final body = await _bodyFor('claude-sonnet-5', dir);
      final config = body['output_config'] as Map<String, dynamic>;

      expect(config['effort'], 'low');
    });

    test('is withheld from Haiku, which rejects it outright', () async {
      // Haiku answers 400 when effort is present. Sending it anyway turns the
      // cheapest model in the range into one that cannot be used at all.
      final body = await _bodyFor('claude-haiku-4-5', dir);
      final config = body['output_config'] as Map<String, dynamic>;

      expect(config.containsKey('effort'), isFalse);
    });

    test('the format is still requested either way', () async {
      for (final model in ['claude-sonnet-5', 'claude-haiku-4-5']) {
        final body = await _bodyFor(model, dir);
        final config = body['output_config'] as Map<String, dynamic>;

        expect(config['format'], isNotNull, reason: model);
      }
    });

    test('says which models accept it', () {
      expect(ClaudeProvider.supportsEffort('claude-opus-5'), isTrue);
      expect(ClaudeProvider.supportsEffort('claude-sonnet-5'), isTrue);
      expect(ClaudeProvider.supportsEffort('claude-haiku-4-5'), isFalse);
    });
  });
}
