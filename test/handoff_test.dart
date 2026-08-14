import 'dart:convert';
import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// Stdin that replays scripted keystrokes.
class _FakeStdin implements Stdin {
  _FakeStdin(this.lines);

  final List<String> lines;
  var _at = 0;

  @override
  String? readLineSync({
    Encoding encoding = systemEncoding,
    bool retainNewlines = false,
  }) =>
      _at < lines.length ? lines[_at++] : null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sink implements IOSink {
  final buffer = StringBuffer();

  @override
  void writeln([Object? object = '']) => buffer.writeln(object);

  @override
  void write(Object? object) => buffer.write(object);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

HandoffItem _item(int id) => HandoffItem(
      scriptId: id,
      title: 'Video $id',
      description: 'Body of $id',
      tags: ['alpha', 'beta'],
      videoPath: '/tmp/video$id.mp4',
    );

void main() {
  late List<String> copied;
  late List<String> revealed;
  late _Sink out;

  HandoffSession session(List<String> keys) => HandoffSession(
        log: Logger(minLevel: LogLevel.error),
        input: _FakeStdin(keys),
        output: out,
        copy: (text) async => copied.add(text),
        reveal: (path) async => revealed.add(path),
      );

  setUp(() {
    copied = [];
    revealed = [];
    out = _Sink();
  });

  test('copies one field at a time, in the order the form asks for them', () {
    // Two fields on the clipboard at once cannot be pasted separately; the
    // whole point is that each paste is unambiguous.
    return session(['', '', 'y']).run([_item(1)]).then((_) {
      expect(copied, ['Body of 1', 'alpha, beta']);
    });
  });

  test('reveals the file so it can be dragged onto the upload page', () async {
    await session(['', '', 'y']).run([_item(1)]);
    expect(revealed, ['/tmp/video1.mp4']);
  });

  test('records only what was confirmed as uploaded', () async {
    final done = await session(['', '', 'y', '', '', 'n']).run([
      _item(1),
      _item(2),
    ]);

    // #2 was walked through but never confirmed, so it must stay pending —
    // recording it would mean the API never picks it up either.
    expect(done, [1]);
  });

  test('skipping a video mid-way leaves it unrecorded', () async {
    final done = await session(['s', '', '', 'y']).run([_item(1), _item(2)]);
    expect(done, [2]);
  });

  test('quitting stops the walk and keeps what came before', () async {
    final done = await session(['', '', 'y', '', '', 'q']).run([
      _item(1),
      _item(2),
      _item(3),
    ]);

    expect(done, [1]);
  });

  test('an empty queue is not an error', () async {
    expect(await session([]).run([]), isEmpty);
  });

  test('tags go in as one comma-separated line, the way YouTube reads them',
      () {
    expect(_item(1).tagLine, 'alpha, beta');
  });
}
