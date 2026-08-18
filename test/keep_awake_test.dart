import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// Whether anything is currently holding the machine awake on our behalf.
Future<bool> _caffeinateRunning() async {
  final result = await Process.run('pmset', ['-g', 'assertions']);
  return (result.stdout as String).contains('caffeinate command-line tool');
}

void main() {
  final log = Logger(minLevel: LogLevel.error, useColor: false, sink: (_) {});

  test('holds a power assertion and gives it back', () async {
    // The reason this exists: a paced upload run is mostly spent deliberately
    // idle, and this machine is set to sleep after a minute of it.
    final before = await _caffeinateRunning();
    expect(before, isFalse, reason: 'nothing should be held before the test');

    final awake = await KeepAwake.hold(log);
    await Future<void>.delayed(const Duration(milliseconds: 800));
    expect(await _caffeinateRunning(), isTrue);

    awake.release();
    await Future<void>.delayed(const Duration(milliseconds: 800));
    expect(await _caffeinateRunning(), isFalse,
        reason: 'a released machine must be free to sleep again');
  }, testOn: 'mac-os');

  test('releasing twice is not an error', () async {
    // The publish stage releases in a finally, which can run after an early
    // return has already released.
    final awake = await KeepAwake.hold(log);
    awake.release();
    expect(awake.release, returnsNormally);
  }, testOn: 'mac-os');

  test('does nothing at all off macOS', () async {
    // caffeinate is a macOS tool; elsewhere the job still runs, it is just
    // interruptible.
    final awake = await KeepAwake.hold(log);
    expect(awake.release, returnsNormally);
  }, testOn: '!mac-os');
}
