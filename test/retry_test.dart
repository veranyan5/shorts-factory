import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

Logger _quiet() => Logger(minLevel: LogLevel.error, useColor: false);

void main() {
  test('returns the value when the action succeeds', () async {
    final result = await withRetry(
      () async => 'ok',
      maxAttempts: 3,
      log: _quiet(),
    );
    expect(result, 'ok');
  });

  test('retries a transient failure and then succeeds', () async {
    var calls = 0;
    final result = await withRetry(
      () async {
        calls++;
        if (calls < 2) throw TransientFailure('busy');
        return calls;
      },
      maxAttempts: 3,
      log: _quiet(),
      baseDelay: Duration.zero,
    );

    expect(result, 2);
    expect(calls, 2);
  });

  test('gives up as a permanent failure after the last attempt', () {
    expect(
      withRetry(
        () async => throw TransientFailure('busy'),
        maxAttempts: 2,
        log: _quiet(),
        baseDelay: Duration.zero,
      ),
      throwsA(isA<PermanentFailure>()),
    );
  });

  test('does not retry a permanent failure', () async {
    var calls = 0;
    await expectLater(
      withRetry(
        () async {
          calls++;
          throw PermanentFailure('bad key');
        },
        maxAttempts: 5,
        log: _quiet(),
        baseDelay: Duration.zero,
      ),
      throwsA(isA<PermanentFailure>()),
    );
    expect(calls, 1);
  });

  test('a retry-after of zero does not cancel the backoff', () async {
    // Anthropic answers an overloaded 529 with `retry-after: 0`. Honouring it
    // literally retried instantly and hammered a server that had just said it
    // was out of capacity.
    var calls = 0;
    final started = DateTime.now();

    await withRetry(
      () async {
        calls++;
        if (calls < 2) {
          throw TransientFailure('overloaded', retryAfter: Duration.zero);
        }
        return calls;
      },
      maxAttempts: 3,
      log: _quiet(),
      baseDelay: const Duration(milliseconds: 120),
    );

    expect(DateTime.now().difference(started).inMilliseconds,
        greaterThanOrEqualTo(120));
  });

  test('waits longer when the server asks for longer', () async {
    var calls = 0;
    final started = DateTime.now();

    await withRetry(
      () async {
        calls++;
        if (calls < 2) {
          throw TransientFailure('slow down',
              retryAfter: const Duration(milliseconds: 300));
        }
        return calls;
      },
      maxAttempts: 3,
      log: _quiet(),
      baseDelay: const Duration(milliseconds: 10),
    );

    expect(DateTime.now().difference(started).inMilliseconds,
        greaterThanOrEqualTo(300));
  });
}
