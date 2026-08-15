import 'dart:convert';
import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// Feeds canned keystrokes to the session and records what it printed.
class _FakeStdin implements Stdin {
  _FakeStdin(this.answers);

  final List<String> answers;
  int _read = 0;

  @override
  String? readLineSync({
    Encoding encoding = systemEncoding,
    bool retainNewlines = false,
  }) =>
      _read < answers.length ? answers[_read++] : 'q';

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

ReviewItem _item(int id) => ReviewItem(
      scriptId: id,
      title: 'Title $id',
      description: 'Description $id',
      videoPath: '/tmp/short_$id.mp4',
      seconds: 24.0,
    );

ReviewSession _session(List<String> answers, {List<String>? opened}) =>
    ReviewSession(
      log: Logger(minLevel: LogLevel.error, useColor: false),
      input: _FakeStdin(answers),
      output: _Sink(),
      open: (path) async => opened?.add(path),
    );

void main() {
  test('unverified claims are shown before the decision', () async {
    // The point of the fact check is that a person hears about the doubt
    // *before* approving, not that it sits in a JSON file nobody opens.
    final sink = _Sink();
    final session = ReviewSession(
      log: Logger(minLevel: LogLevel.error, useColor: false),
      input: _FakeStdin(['a']),
      output: sink,
      open: (_) async {},
    );

    await session.run([
      ReviewItem(
        scriptId: 1,
        title: 'Title',
        description: 'Description',
        videoPath: '/tmp/a.mp4',
        seconds: 20,
        concerns: const ['doubtful: Toasters pop left — cannot confirm.'],
      ),
    ]);

    expect(sink.buffer.toString(), contains('Unverified claims'));
    expect(sink.buffer.toString(), contains('Toasters pop left'));
  });

  test('a clean video shows no claims section', () async {
    final sink = _Sink();
    final session = ReviewSession(
      log: Logger(minLevel: LogLevel.error, useColor: false),
      input: _FakeStdin(['a']),
      output: sink,
      open: (_) async {},
    );

    await session.run([
      ReviewItem(
        scriptId: 1,
        title: 'Title',
        description: 'Description',
        videoPath: '/tmp/a.mp4',
        seconds: 20,
      ),
    ]);

    expect(sink.buffer.toString(), isNot(contains('Unverified claims')));
  });

  test('records an approval and a rejection', () async {
    final decisions =
        await _session(['a', 'r', 'too slow']).run([_item(1), _item(2)]);

    expect(decisions[1]!.approved, isTrue);
    expect(decisions[2]!.approved, isFalse);
    expect(decisions[2]!.note, 'too slow');
  });

  test('opens every video it asks about', () async {
    final opened = <String>[];
    await _session(['a', 'a'], opened: opened).run([_item(1), _item(2)]);

    expect(opened, ['/tmp/short_1.mp4', '/tmp/short_2.mp4']);
  });

  test('skip leaves no decision, so it comes back next time', () async {
    final decisions = await _session(['s', 'a']).run([_item(1), _item(2)]);

    expect(decisions.containsKey(1), isFalse);
    expect(decisions[2]!.approved, isTrue);
  });

  test('quit keeps what was already decided', () async {
    final decisions =
        await _session(['a', 'q']).run([_item(1), _item(2), _item(3)]);

    expect(decisions.keys, [1]);
  });

  test('re-asks after an answer it does not understand', () async {
    final decisions = await _session(['maybe', 'a']).run([_item(1)]);

    expect(decisions[1]!.approved, isTrue);
  });

  test('does not re-ask about a video already decided', () async {
    final opened = <String>[];
    final existing = {
      1: Approval(scriptId: 1, approved: true, decidedAt: DateTime.now()),
    };

    final decisions = await _session(['r', ''], opened: opened)
        .run([_item(1), _item(2)], existing: existing);

    expect(opened, ['/tmp/short_2.mp4']);
    expect(decisions[1]!.approved, isTrue);
    expect(decisions[2]!.approved, isFalse);
  });

  test('an empty rejection note is stored as no note', () async {
    final decisions = await _session(['r', '']).run([_item(1)]);

    expect(decisions[1]!.note, isNull);
  });

  group('persistence', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('sf_review'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('reads back what was written', () {
      final path = '${dir.path}/approvals.json';
      File(path).writeAsStringSync(jsonEncode({
        'decisions': [
          {
            'script_id': 4,
            'approved': true,
            'decided_at': '2026-08-14T10:00:00.000',
          },
        ],
      }));

      final loaded = ReviewSession.load(path);
      expect(loaded[4]!.approved, isTrue);
    });

    test('treats a missing file as nothing decided', () {
      expect(ReviewSession.load('${dir.path}/nope.json'), isEmpty);
    });

    test('treats a corrupt file as nothing decided', () {
      final path = '${dir.path}/broken.json';
      File(path).writeAsStringSync('{not json');
      expect(ReviewSession.load(path), isEmpty);
    });
  });
}
