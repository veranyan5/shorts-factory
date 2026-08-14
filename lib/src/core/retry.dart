import 'dart:async';
import 'dart:math';

import 'logger.dart';

/// Thrown by providers for failures that are worth another attempt
/// (429, 5xx, timeouts, socket errors).
class TransientFailure implements Exception {
  TransientFailure(this.message, {this.retryAfter});

  final String message;

  /// Honored verbatim when the server sent a `retry-after` header.
  final Duration? retryAfter;

  @override
  String toString() => 'TransientFailure: $message';
}

/// Thrown for failures that will fail identically on every retry
/// (bad API key, malformed request, invalid model name).
class PermanentFailure implements Exception {
  PermanentFailure(this.message);

  final String message;

  @override
  String toString() => 'PermanentFailure: $message';
}

/// Runs [action], retrying only [TransientFailure] with exponential backoff
/// and jitter. Anything else propagates immediately.
Future<T> withRetry<T>(
  Future<T> Function() action, {
  required int maxAttempts,
  required Logger log,
  String label = 'request',
  Duration baseDelay = const Duration(seconds: 2),
  Duration maxDelay = const Duration(seconds: 60),
}) async {
  final random = Random();
  var attempt = 0;

  while (true) {
    attempt++;
    try {
      return await action();
    } on TransientFailure catch (failure) {
      if (attempt >= maxAttempts) {
        throw PermanentFailure(
          '$label failed after $attempt attempts: ${failure.message}',
        );
      }

      final backoff = baseDelay * pow(2, attempt - 1).toDouble();
      final jitter = Duration(milliseconds: random.nextInt(1000));
      var delay = backoff + jitter;

      // A `retry-after` header may only push the wait out, never pull it in.
      // Anthropic answers an overloaded 529 with `retry-after: 0`, and
      // honouring that literally would retry instantly — hammering a server
      // that just said it is out of capacity.
      final hint = failure.retryAfter;
      if (hint != null && hint > delay) delay = hint;
      if (delay > maxDelay) delay = maxDelay;

      log.warn(
        '$label attempt $attempt/$maxAttempts failed (${failure.message}). '
        'Retrying in ${delay.inSeconds}s.',
      );
      await Future<void>.delayed(delay);
    }
  }
}
