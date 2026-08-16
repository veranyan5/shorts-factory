import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

class _Fake extends http.BaseClient {
  _Fake(this.body, {this.status = 200});

  final String body;
  final int status;
  Map<String, dynamic>? sent;
  Uri? seen;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    seen = request.url;
    sent = jsonDecode((request as http.Request).body) as Map<String, dynamic>;
    return http.StreamedResponse(Stream.value(utf8.encode(body)), status);
  }
}

String _reply(String text, {int input = 10, int output = 20}) => jsonEncode({
      'candidates': [
        {
          'content': {
            'parts': [
              {'text': text},
            ],
          },
          'finishReason': 'STOP',
        },
      ],
      'usageMetadata': {
        'promptTokenCount': input,
        'candidatesTokenCount': output,
      },
    });

void main() {
  late Directory dir;

  Env env() {
    final file = File('${dir.path}/.env')
      ..writeAsStringSync('GEMINI_API_KEY=test-key\n');
    return Env.load(file.path);
  }

  GeminiProvider provider(_Fake fake) => GeminiProvider(
        model: 'gemini-3.1-flash-lite',
        timeout: const Duration(seconds: 5),
        env: env(),
        httpClient: fake,
      );

  Future<LlmResult> ask(_Fake fake) => provider(fake).generateJson(
        LlmRequest(
          system: 'system',
          prompt: 'prompt',
          jsonSchema: const {
            'type': 'object',
            'additionalProperties': false,
            'required': ['topic'],
            'properties': {
              'topic': {'type': 'string'},
            },
          },
          maxTokens: 500,
        ),
      );

  setUp(() => dir = Directory.systemTemp.createTempSync('sf_gemini'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('returns the JSON the model produced', () async {
    final fake = _Fake(_reply('{"topic":"Kitchen tools"}'));
    final result = await ask(fake);

    expect(result.json['topic'], 'Kitchen tools');
  });

  test('asks for JSON constrained by the schema', () async {
    final fake = _Fake(_reply('{"topic":"x"}'));
    await ask(fake);

    final config = fake.sent!['generationConfig'] as Map<String, dynamic>;
    expect(config['responseMimeType'], 'application/json');
    expect(config['responseSchema'], isNotNull);
  });

  group('translating the schema', () {
    test('drops additionalProperties, which Gemini rejects', () {
      // Every schema in this project carries it because Anthropic demands it.
      // Sent to Gemini it fails the whole request.
      final converted = GeminiProvider.toGeminiSchema(const {
        'type': 'object',
        'additionalProperties': false,
        'properties': {
          'a': {'type': 'string'},
        },
      }) as Map;

      expect(converted.containsKey('additionalProperties'), isFalse);
      expect(converted['type'], 'object');
    });

    test('strips it from nested objects too', () {
      final converted = GeminiProvider.toGeminiSchema(const {
        'type': 'object',
        'properties': {
          'items': {
            'type': 'array',
            'items': {
              'type': 'object',
              'additionalProperties': false,
              'properties': {
                'b': {'type': 'string'},
              },
            },
          },
        },
      });

      expect(converted.toString(), isNot(contains('additionalProperties')));
    });

    test('keeps what carries meaning', () {
      final converted = GeminiProvider.toGeminiSchema(const {
        'type': 'object',
        'required': ['status'],
        'properties': {
          'status': {
            'type': 'string',
            'enum': ['a', 'b'],
            'description': 'why',
          },
        },
      }).toString();

      expect(converted, contains('required'));
      expect(converted, contains('enum'));
      expect(converted, contains('description'));
    });
  });

  group('failures are typed the way the retry logic expects', () {
    test('a rate limit is worth retrying', () {
      expect(ask(_Fake('', status: 429)), throwsA(isA<TransientFailure>()));
    });

    test('a server error is worth retrying', () {
      expect(ask(_Fake('', status: 503)), throwsA(isA<TransientFailure>()));
    });

    test('a rejected request is not', () {
      expect(ask(_Fake('bad model', status: 400)),
          throwsA(isA<PermanentFailure>()));
    });

    test('an empty answer is retried, not treated as a result', () async {
      // Usually a safety stop or a truncation, and both are worth one more
      // attempt with the same prompt.
      final fake = _Fake(jsonEncode({
        'candidates': [
          {'finishReason': 'SAFETY'},
        ],
      }));

      expect(ask(fake), throwsA(isA<TransientFailure>()));
    });

    test('text that is not JSON is retried', () {
      expect(ask(_Fake(_reply('sorry, I cannot'))),
          throwsA(isA<TransientFailure>()));
    });
  });

  test('reports what the call cost', () async {
    final fake = _Fake(_reply('{"topic":"x"}', input: 1000000, output: 0));
    final result = await ask(fake);

    // A million input tokens at the published price for this model.
    expect(result.usage.inputTokens, 1000000);
    expect(result.usage.costUsd, closeTo(0.125, 0.001));
  });
}
