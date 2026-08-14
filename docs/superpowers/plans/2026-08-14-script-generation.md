# Stage 2 — Script Generation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn each selected idea into a narrated 20–30 second script that is already segmented into visual scenes carrying stock-footage search queries.

**Architecture:** One structured-output LLM call per idea produces `narration` plus a `scenes` array whose text fragments must reconcile exactly with the narration. A local validator enforces that invariant plus scene/query/duration/opener rules; a failing script is regenerated once with the specific problems fed back, then the idea is skipped. Results are checkpointed per idea id so a rerun regenerates only what is missing.

**Tech Stack:** Dart 3.12 (SDK constraint `^3.6.0`), packages already in `pubspec.yaml` — `args`, `http`, `path`, `yaml`, dev: `test`, `lints`. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-08-14-script-generation-design.md`

## Global Constraints

- **No new pub dependencies.** Everything needed is already in `pubspec.yaml`.
- **`dart analyze` must report "No issues found!"** after every task. `analysis_options.yaml` enables `package:lints/recommended.yaml` plus `strict-casts` and `strict-raw-types`.
- **`dart test` must be green** after every task.
- **Git is not initialised in this project** (owner's decision). Wherever the standard workflow would commit, run the two commands above instead and confirm both pass before moving on.
- **Code, comments, identifiers and user-facing strings are English.** Chat is Russian; the repo is not.
- **The API's JSON Schema subset forbids `minItems`, `maxItems`, `minLength`, `maxLength` and numeric ranges.** Every object needs `additionalProperties: false` and a complete `required` list. `enum` is allowed. Count and length rules therefore live in Dart.
- **Follow the stage-1 patterns already in the repo:** `TransientFailure` / `PermanentFailure` from `lib/src/core/retry.dart`, `withRetry` for network retries, atomic writes via `writeJsonFile`, resume guarded on topic + provider.
- **Scene text is authoritative; seconds are estimates.** No code may treat `estimatedStart` / `estimatedEnd` as final timings.
- **Test files live in `test/` and import `package:shorts_factory/shorts_factory.dart`.** Anything a test needs must be exported from that barrel file.

---

## File Structure

| File | Responsibility |
|---|---|
| `lib/src/config/app_config.dart` (modify) | Add `ScriptsConfig`, parse the `scripts:` block, validate its ranges |
| `config/config.yaml` (modify) | Add the `scripts:` section |
| `lib/src/models/script.dart` (create) | `Script` and `Scene` value types, JSON in/out, hook extraction, timing derivation |
| `lib/src/scripts/script_prompts.dart` (create) | System prompt, per-idea prompt, correction prompt, response JSON Schema |
| `lib/src/scripts/script_validator.dart` (create) | All validation rules; returns human-readable problems |
| `lib/src/scripts/script_generator.dart` (create) | Per-idea orchestration: call → validate → one corrective retry → skip |
| `lib/src/llm/mock_provider.dart` (modify) | Dispatch on requested schema so offline runs cover stage 2 |
| `lib/src/core/paths.dart` (modify) | `rawScriptsFile`, `scriptsFile` |
| `lib/src/cli/runner.dart` (modify) | `--generate-scripts`, the stage itself, resume, status line |
| `lib/shorts_factory.dart` (modify) | Export the new types |
| `README.md` (modify) | Mark stage 2 done, document the new flag and output |
| `test/script_model_test.dart` (create) | Model round trip, hook extraction, timing derivation |
| `test/script_validator_test.dart` (create) | Every validation rule, at and outside its boundary |
| `test/script_generator_test.dart` (create) | Retry-then-skip behaviour against a fake provider |

---

### Task 1: Scripts configuration

**Files:**
- Modify: `lib/src/config/app_config.dart`
- Modify: `config/config.yaml`
- Test: `test/scripts_config_test.dart` (create)

**Interfaces:**
- Consumes: `AppConfig.load(String path)`, `ConfigException` — both already exist.
- Produces: `AppConfig.scripts` returning `ScriptsConfig` with fields `minScenes` (int), `maxScenes` (int), `minQueriesPerScene` (int), `maxQueriesPerScene` (int), `wordsPerSecond` (double), `durationTolerance` (double), `bannedOpeners` (`List<String>`, lowercased at parse time).

- [ ] **Step 1: Write the failing test**

Create `test/scripts_config_test.dart`:

```dart
import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// Writes a config file into a temp dir and returns its path.
String _writeConfig(Directory dir, String body) {
  final file = File('${dir.path}/config.yaml');
  file.writeAsStringSync(body);
  return file.path;
}

const _minimal = '''
topic: "Tigers"
ideas:
  weights:
    viral: 0.30
    curiosity: 0.30
    shareability: 0.20
    visual: 0.20
''';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('sf_config_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('applies defaults when the scripts section is absent', () {
    final config = AppConfig.load(_writeConfig(dir, _minimal));

    expect(config.scripts.minScenes, 3);
    expect(config.scripts.maxScenes, 6);
    expect(config.scripts.minQueriesPerScene, 2);
    expect(config.scripts.maxQueriesPerScene, 5);
    expect(config.scripts.wordsPerSecond, closeTo(2.6, 0.001));
    expect(config.scripts.durationTolerance, closeTo(1.2, 0.001));
    expect(config.scripts.bannedOpeners, isNotEmpty);
  });

  test('reads values from the scripts section', () {
    final config = AppConfig.load(_writeConfig(dir, '''
$_minimal
scripts:
  min_scenes: 2
  max_scenes: 4
  words_per_second: 2.0
  banned_openers:
    - "Hello Everyone"
'''));

    expect(config.scripts.minScenes, 2);
    expect(config.scripts.maxScenes, 4);
    expect(config.scripts.wordsPerSecond, closeTo(2.0, 0.001));
    // Openers are lowercased at parse time so the validator can compare
    // without repeating the normalisation.
    expect(config.scripts.bannedOpeners, ['hello everyone']);
  });

  test('rejects min_scenes greater than max_scenes', () {
    expect(
      () => AppConfig.load(_writeConfig(dir, '''
$_minimal
scripts:
  min_scenes: 7
  max_scenes: 3
''')),
      throwsA(isA<ConfigException>()),
    );
  });

  test('rejects a non-positive words_per_second', () {
    expect(
      () => AppConfig.load(_writeConfig(dir, '''
$_minimal
scripts:
  words_per_second: 0
''')),
      throwsA(isA<ConfigException>()),
    );
  });

  test('rejects a duration tolerance below 1.0', () {
    expect(
      () => AppConfig.load(_writeConfig(dir, '''
$_minimal
scripts:
  duration_tolerance: 0.8
''')),
      throwsA(isA<ConfigException>()),
    );
  });
}
```

- [ ] **Step 2: Run the test and verify it fails**

Run: `dart test test/scripts_config_test.dart`
Expected: FAIL — `The getter 'scripts' isn't defined for the type 'AppConfig'`.

- [ ] **Step 3: Add `ScriptsConfig` to `app_config.dart`**

Add the class near the other config classes:

```dart
class ScriptsConfig {
  ScriptsConfig({
    required this.minScenes,
    required this.maxScenes,
    required this.minQueriesPerScene,
    required this.maxQueriesPerScene,
    required this.wordsPerSecond,
    required this.durationTolerance,
    required this.bannedOpeners,
  });

  final int minScenes;
  final int maxScenes;
  final int minQueriesPerScene;
  final int maxQueriesPerScene;

  /// Narration pace used to estimate durations locally. Language dependent.
  final double wordsPerSecond;

  /// A script may exceed the target duration by this factor before it is
  /// rejected. 1.2 means "up to 20% over".
  final double durationTolerance;

  /// Lowercased at parse time so the validator compares like with like.
  final List<String> bannedOpeners;

  static const defaultBannedOpeners = [
    'hello everyone',
    'did you know',
    'today we',
    'in this video',
    'welcome back',
  ];
}
```

- [ ] **Step 4: Wire it into `AppConfig`**

Add the field and constructor parameter:

```dart
  final ScriptsConfig scripts;
```

In `AppConfig.load`, after `networkNode`:

```dart
    final scriptsNode = _asMap(root['scripts']);
```

and inside the `AppConfig(...)` construction:

```dart
      scripts: ScriptsConfig(
        minScenes: _int(scriptsNode['min_scenes'], 3),
        maxScenes: _int(scriptsNode['max_scenes'], 6),
        minQueriesPerScene: _int(scriptsNode['min_queries_per_scene'], 2),
        maxQueriesPerScene: _int(scriptsNode['max_queries_per_scene'], 5),
        wordsPerSecond: _double(scriptsNode['words_per_second'], 2.6),
        durationTolerance: _double(scriptsNode['duration_tolerance'], 1.2),
        bannedOpeners: _stringList(
          scriptsNode['banned_openers'],
          ScriptsConfig.defaultBannedOpeners,
        ),
      ),
```

Add the helper beside `_double`:

```dart
List<String> _stringList(Object? value, List<String> fallback) {
  if (value is! List || value.isEmpty) return fallback;
  return value
      .map((item) => item.toString().trim().toLowerCase())
      .where((item) => item.isNotEmpty)
      .toList();
}
```

Add to `_validate()`:

```dart
    if (scripts.minScenes < 1) {
      throw ConfigException('`scripts.min_scenes` must be at least 1.');
    }
    if (scripts.maxScenes < scripts.minScenes) {
      throw ConfigException(
        '`scripts.max_scenes` must be greater than or equal to '
        '`scripts.min_scenes`.',
      );
    }
    if (scripts.minQueriesPerScene < 1) {
      throw ConfigException(
        '`scripts.min_queries_per_scene` must be at least 1.',
      );
    }
    if (scripts.maxQueriesPerScene < scripts.minQueriesPerScene) {
      throw ConfigException(
        '`scripts.max_queries_per_scene` must be greater than or equal to '
        '`scripts.min_queries_per_scene`.',
      );
    }
    if (scripts.wordsPerSecond <= 0) {
      throw ConfigException('`scripts.words_per_second` must be positive.');
    }
    if (scripts.durationTolerance < 1.0) {
      throw ConfigException(
        '`scripts.duration_tolerance` must be at least 1.0.',
      );
    }
```

`copyWith` must pass `scripts: scripts` through unchanged.

- [ ] **Step 5: Add the section to `config/config.yaml`**

Insert after the `video:` block:

```yaml
scripts:
  min_scenes: 3
  max_scenes: 6
  min_queries_per_scene: 2
  max_queries_per_scene: 5
  words_per_second: 2.6         # narration pace; lower for Russian (~2.0)
  duration_tolerance: 1.2       # reject if the estimate runs 20%+ over target
  banned_openers:
    - "hello everyone"
    - "did you know"
    - "today we"
    - "in this video"
    - "welcome back"
```

- [ ] **Step 6: Run the tests and verify they pass**

Run: `dart test test/scripts_config_test.dart`
Expected: PASS, 5 tests.

- [ ] **Step 7: Checkpoint**

Run: `dart analyze && dart test`
Expected: "No issues found!" and all tests passing.

---

### Task 2: Script and Scene models

**Files:**
- Create: `lib/src/models/script.dart`
- Modify: `lib/shorts_factory.dart`
- Test: `test/script_model_test.dart` (create)

**Interfaces:**
- Consumes: nothing from earlier tasks.
- Produces:
  - `Scene({required int index, required String text, required String description, required String footageType, required List<String> searchQueries, double estimatedStart = 0, double estimatedEnd = 0})`, with `Scene.tryParse(Object? node, {required int index})` returning `Scene?`, `Scene.fromJson(Map<String, dynamic>)`, `toJson()`, and `copyWith({double? estimatedStart, double? estimatedEnd})`.
  - `Script({required int id, required int ideaId, required String title, required String narration, required List<Scene> scenes})` with `Script.hookFrom(String narration)` (static), `Script.wordCount(String text)` (static), `hook` getter, `estimatedSeconds` field, `withDerivedTimings(double wordsPerSecond)`, `copyWith({int? id})`, `toJson()`, `Script.fromJson(Map<String, dynamic>)`.

- [ ] **Step 1: Write the failing test**

Create `test/script_model_test.dart`:

```dart
import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

Scene _scene(int index, String text) => Scene(
      index: index,
      text: text,
      description: 'description $index',
      footageType: 'wildlife',
      searchQueries: ['query a', 'query b'],
    );

void main() {
  group('Script.hookFrom', () {
    test('takes the first sentence', () {
      expect(
        Script.hookFrom('Tigers cannot purr. They roar instead.'),
        'Tigers cannot purr.',
      );
    });

    test('handles question and exclamation marks', () {
      expect(Script.hookFrom('Why not? Because of the bone.'), 'Why not?');
      expect(Script.hookFrom('Look at this! Now closer.'), 'Look at this!');
    });

    test('returns the whole text when there is no terminator', () {
      expect(Script.hookFrom('One single clause'), 'One single clause');
    });

    test('returns an empty string for blank narration', () {
      expect(Script.hookFrom('   '), '');
    });
  });

  group('Script.wordCount', () {
    test('counts whitespace-separated words', () {
      expect(Script.wordCount('one two three'), 3);
    });

    test('ignores repeated and surrounding whitespace', () {
      expect(Script.wordCount('  one   two \n three  '), 3);
    });

    test('is zero for blank text', () {
      expect(Script.wordCount('   '), 0);
    });
  });

  group('withDerivedTimings', () {
    test('produces contiguous scene timings summing to the total', () {
      final script = Script(
        id: 1,
        ideaId: 7,
        title: 'T',
        narration: 'aa bb cc dd. ee ff gg hh.',
        scenes: [_scene(0, 'aa bb cc dd.'), _scene(1, 'ee ff gg hh.')],
      ).withDerivedTimings(2.0);

      // 4 words at 2 words/second = 2 seconds per scene.
      expect(script.scenes[0].estimatedStart, closeTo(0.0, 0.001));
      expect(script.scenes[0].estimatedEnd, closeTo(2.0, 0.001));
      expect(script.scenes[1].estimatedStart, closeTo(2.0, 0.001));
      expect(script.scenes[1].estimatedEnd, closeTo(4.0, 0.001));
      expect(script.estimatedSeconds, closeTo(4.0, 0.001));
    });
  });

  group('Scene.tryParse', () {
    test('parses a well-formed scene', () {
      final scene = Scene.tryParse({
        'text': 'Tigers cannot purr.',
        'description': 'close-up of a tiger',
        'footage_type': 'wildlife',
        'search_queries': ['tiger close up', 'tiger jungle'],
      }, index: 0);

      expect(scene, isNotNull);
      expect(scene!.searchQueries.length, 2);
      expect(scene.footageType, 'wildlife');
    });

    test('returns null when text is missing', () {
      expect(Scene.tryParse({'description': 'x'}, index: 0), isNull);
      expect(Scene.tryParse('not an object', index: 0), isNull);
    });

    test('drops blank queries and trims the rest', () {
      final scene = Scene.tryParse({
        'text': 'a',
        'description': 'b',
        'footage_type': 'other',
        'search_queries': ['  tiger  ', '', '   '],
      }, index: 0);

      expect(scene!.searchQueries, ['tiger']);
    });

    test('falls back to "other" for an unknown footage type', () {
      final scene = Scene.tryParse({
        'text': 'a',
        'description': 'b',
        'footage_type': 'cinematic-drone-shot',
        'search_queries': ['x'],
      }, index: 0);

      expect(scene!.footageType, 'other');
    });
  });

  test('Script survives a JSON round trip', () {
    final original = Script(
      id: 3,
      ideaId: 9,
      title: 'Tigers',
      narration: 'aa bb. cc dd.',
      scenes: [_scene(0, 'aa bb.'), _scene(1, 'cc dd.')],
    ).withDerivedTimings(2.6);

    final restored = Script.fromJson(original.toJson());

    expect(restored.id, original.id);
    expect(restored.ideaId, original.ideaId);
    expect(restored.narration, original.narration);
    expect(restored.hook, original.hook);
    expect(restored.estimatedSeconds, closeTo(original.estimatedSeconds, 0.01));
    expect(restored.scenes.length, 2);
    expect(restored.scenes[1].searchQueries, original.scenes[1].searchQueries);
    expect(restored.scenes[1].estimatedEnd,
        closeTo(original.scenes[1].estimatedEnd, 0.01));
  });
}
```

- [ ] **Step 2: Run the test and verify it fails**

Run: `dart test test/script_model_test.dart`
Expected: FAIL — `Undefined name 'Script'`.

- [ ] **Step 3: Create `lib/src/models/script.dart`**

```dart
/// A narrated short-form script, already segmented into visual scenes.
///
/// Scene boundaries are expressed as fragments of [narration], never as
/// timestamps: the model cannot know how fast the eventual voice will read
/// the text. Seconds are derived locally and are estimates only — stage 5
/// replaces them with durations measured from the real audio.
class Script {
  Script({
    required this.id,
    required this.ideaId,
    required this.title,
    required this.narration,
    required this.scenes,
    this.estimatedSeconds = 0,
  });

  final int id;
  final int ideaId;
  final String title;
  final String narration;
  final List<Scene> scenes;
  final double estimatedSeconds;

  /// The first sentence of the narration — the part that has to earn the
  /// viewer's attention.
  String get hook => hookFrom(narration);

  static String hookFrom(String narration) {
    final trimmed = narration.trim();
    if (trimmed.isEmpty) return '';

    final match = RegExp(r'[.!?]').firstMatch(trimmed);
    if (match == null) return trimmed;
    return trimmed.substring(0, match.end).trim();
  }

  static int wordCount(String text) =>
      text.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;

  /// Recomputes every scene's start/end and the total, from word counts.
  Script withDerivedTimings(double wordsPerSecond) {
    var cursor = 0.0;
    final timed = <Scene>[];

    for (final scene in scenes) {
      final duration = wordCount(scene.text) / wordsPerSecond;
      timed.add(scene.copyWith(
        estimatedStart: cursor,
        estimatedEnd: cursor + duration,
      ));
      cursor += duration;
    }

    return Script(
      id: id,
      ideaId: ideaId,
      title: title,
      narration: narration,
      scenes: timed,
      estimatedSeconds: cursor,
    );
  }

  Script copyWith({int? id}) => Script(
        id: id ?? this.id,
        ideaId: ideaId,
        title: title,
        narration: narration,
        scenes: scenes,
        estimatedSeconds: estimatedSeconds,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'idea_id': ideaId,
        'title': title,
        'hook': hook,
        'narration': narration,
        'estimated_seconds': double.parse(estimatedSeconds.toStringAsFixed(2)),
        'scenes': scenes.map((scene) => scene.toJson()).toList(),
      };

  static Script fromJson(Map<String, dynamic> json) {
    final rawScenes = json['scenes'];
    return Script(
      id: (json['id'] as num?)?.toInt() ?? 0,
      ideaId: (json['idea_id'] as num?)?.toInt() ?? 0,
      title: json['title']?.toString() ?? '',
      narration: json['narration']?.toString() ?? '',
      estimatedSeconds: (json['estimated_seconds'] as num?)?.toDouble() ?? 0,
      scenes: rawScenes is List
          ? rawScenes
              .whereType<Map<String, dynamic>>()
              .map(Scene.fromJson)
              .toList()
          : const [],
    );
  }
}

/// One visual beat of a script: the words spoken over it, what to show, and
/// how to search stock libraries for it.
class Scene {
  Scene({
    required this.index,
    required this.text,
    required this.description,
    required this.footageType,
    required this.searchQueries,
    this.estimatedStart = 0,
    this.estimatedEnd = 0,
  });

  final int index;

  /// An exact fragment of the parent script's narration.
  final String text;

  final String description;
  final String footageType;
  final List<String> searchQueries;

  /// Derived from word counts; overwritten once real audio exists.
  final double estimatedStart;
  final double estimatedEnd;

  /// Kept in sync with the enum in the response schema.
  static const footageTypes = [
    'wildlife',
    'landscape',
    'macro',
    'abstract',
    'people',
    'other',
  ];

  static Scene? tryParse(Object? node, {required int index}) {
    if (node is! Map) return null;

    final text = node['text']?.toString().trim() ?? '';
    if (text.isEmpty) return null;

    final rawQueries = node['search_queries'];
    final queries = rawQueries is List
        ? rawQueries
            .map((query) => query.toString().trim())
            .where((query) => query.isNotEmpty)
            .toList()
        : <String>[];

    final rawType = node['footage_type']?.toString().trim().toLowerCase() ?? '';

    return Scene(
      index: index,
      text: text,
      description: node['description']?.toString().trim() ?? '',
      footageType: footageTypes.contains(rawType) ? rawType : 'other',
      searchQueries: queries,
    );
  }

  Scene copyWith({double? estimatedStart, double? estimatedEnd}) => Scene(
        index: index,
        text: text,
        description: description,
        footageType: footageType,
        searchQueries: searchQueries,
        estimatedStart: estimatedStart ?? this.estimatedStart,
        estimatedEnd: estimatedEnd ?? this.estimatedEnd,
      );

  Map<String, dynamic> toJson() => {
        'index': index,
        'text': text,
        'description': description,
        'footage_type': footageType,
        'search_queries': searchQueries,
        'estimated_start': double.parse(estimatedStart.toStringAsFixed(2)),
        'estimated_end': double.parse(estimatedEnd.toStringAsFixed(2)),
      };

  static Scene fromJson(Map<String, dynamic> json) => Scene(
        index: (json['index'] as num?)?.toInt() ?? 0,
        text: json['text']?.toString() ?? '',
        description: json['description']?.toString() ?? '',
        footageType: json['footage_type']?.toString() ?? 'other',
        searchQueries: (json['search_queries'] as List?)
                ?.map((query) => query.toString())
                .toList() ??
            const [],
        estimatedStart: (json['estimated_start'] as num?)?.toDouble() ?? 0,
        estimatedEnd: (json['estimated_end'] as num?)?.toDouble() ?? 0,
      );
}
```

- [ ] **Step 4: Export from the barrel file**

In `lib/shorts_factory.dart` add, keeping the list alphabetical:

```dart
export 'src/models/script.dart';
```

- [ ] **Step 5: Run the tests and verify they pass**

Run: `dart test test/script_model_test.dart`
Expected: PASS, 12 tests.

- [ ] **Step 6: Checkpoint**

Run: `dart analyze && dart test`
Expected: "No issues found!" and all tests passing.

---

### Task 3: Script validator

**Files:**
- Create: `lib/src/scripts/script_validator.dart`
- Modify: `lib/shorts_factory.dart`
- Test: `test/script_validator_test.dart` (create)

**Interfaces:**
- Consumes: `Script`, `Scene` (Task 2); `ScriptsConfig`, `VideoConfig` (Task 1 and existing).
- Produces: `ScriptValidator({required ScriptsConfig scripts, required VideoConfig video})` with `List<String> validate(Script script)` — an empty list means valid. Also `static String normalizeWhitespace(String text)`.

- [ ] **Step 1: Write the failing test**

Create `test/script_validator_test.dart`:

```dart
import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

ScriptsConfig _scriptsConfig({
  int minScenes = 2,
  int maxScenes = 4,
  int minQueries = 2,
  int maxQueries = 5,
  double wordsPerSecond = 2.0,
  double tolerance = 1.2,
}) =>
    ScriptsConfig(
      minScenes: minScenes,
      maxScenes: maxScenes,
      minQueriesPerScene: minQueries,
      maxQueriesPerScene: maxQueries,
      wordsPerSecond: wordsPerSecond,
      durationTolerance: tolerance,
      bannedOpeners: const ['hello everyone', 'did you know'],
    );

VideoConfig _videoConfig({int seconds = 25}) =>
    VideoConfig(durationSeconds: seconds, resolution: '1080x1920', fps: 30);

Scene _scene(
  int index,
  String text, {
  List<String>? queries,
  String description = 'a visual description',
}) =>
    Scene(
      index: index,
      text: text,
      description: description,
      footageType: 'wildlife',
      searchQueries: queries ?? const ['tiger jungle', 'tiger close up'],
    );

/// Two scenes, four words each: 8 words at 2 words/sec = 4 seconds.
Script _validScript() => Script(
      id: 1,
      ideaId: 1,
      title: 'Tigers',
      narration: 'Tigers cannot purr properly. They roar at rivals.',
      scenes: [
        _scene(0, 'Tigers cannot purr properly.'),
        _scene(1, 'They roar at rivals.'),
      ],
    ).withDerivedTimings(2.0);

ScriptValidator _validator({ScriptsConfig? scripts, VideoConfig? video}) =>
    ScriptValidator(
      scripts: scripts ?? _scriptsConfig(),
      video: video ?? _videoConfig(),
    );

void main() {
  test('accepts a well-formed script', () {
    expect(_validator().validate(_validScript()), isEmpty);
  });

  group('coverage', () {
    test('accepts scenes that differ only in whitespace', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Tigers cannot purr properly.  They roar at rivals.',
        scenes: [
          _scene(0, 'Tigers cannot   purr properly.'),
          _scene(1, '  They roar at rivals.  '),
        ],
      ).withDerivedTimings(2.0);

      expect(_validator().validate(script), isEmpty);
    });

    test('rejects a paraphrased scene', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Tigers cannot purr properly. They roar at rivals.',
        scenes: [
          _scene(0, 'Tigers are unable to purr.'),
          _scene(1, 'They roar at rivals.'),
        ],
      ).withDerivedTimings(2.0);

      expect(
        _validator().validate(script),
        contains(startsWith('scene text does not reconstruct the narration')),
      );
    });

    test('rejects a dropped sentence', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Tigers cannot purr properly. They roar at rivals.',
        scenes: [
          _scene(0, 'Tigers cannot purr properly.'),
          _scene(1, 'Tigers cannot purr properly.'),
        ],
      ).withDerivedTimings(2.0);

      expect(_validator().validate(script), isNotEmpty);
    });
  });

  group('scene count', () {
    test('rejects too few scenes', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Tigers cannot purr properly.',
        scenes: [_scene(0, 'Tigers cannot purr properly.')],
      ).withDerivedTimings(2.0);

      expect(
        _validator(scripts: _scriptsConfig(minScenes: 2)).validate(script),
        contains(startsWith('scene count')),
      );
    });

    test('rejects too many scenes', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'One. Two. Three.',
        scenes: [_scene(0, 'One.'), _scene(1, 'Two.'), _scene(2, 'Three.')],
      ).withDerivedTimings(2.0);

      expect(
        _validator(scripts: _scriptsConfig(minScenes: 1, maxScenes: 2))
            .validate(script),
        contains(startsWith('scene count')),
      );
    });
  });

  group('search queries', () {
    test('rejects a scene with too few queries', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Tigers cannot purr properly. They roar at rivals.',
        scenes: [
          _scene(0, 'Tigers cannot purr properly.', queries: ['only one']),
          _scene(1, 'They roar at rivals.'),
        ],
      ).withDerivedTimings(2.0);

      expect(
        _validator().validate(script),
        contains(startsWith('scene 0 has 1 search quer')),
      );
    });

    test('rejects a query longer than eight words', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Tigers cannot purr properly. They roar at rivals.',
        scenes: [
          _scene(0, 'Tigers cannot purr properly.', queries: [
            'one two three four five six seven eight nine',
            'tiger jungle',
          ]),
          _scene(1, 'They roar at rivals.'),
        ],
      ).withDerivedTimings(2.0);

      expect(
        _validator().validate(script),
        contains(startsWith('scene 0 has a search query longer than')),
      );
    });
  });

  group('duration', () {
    test('accepts a script exactly at the tolerance', () {
      // 8 words at 2 w/s = 4s; target 3s with tolerance 1.34 => limit 4.02s.
      final validator = _validator(
        scripts: _scriptsConfig(tolerance: 1.34),
        video: _videoConfig(seconds: 3),
      );
      expect(validator.validate(_validScript()), isEmpty);
    });

    test('rejects a script over the tolerance', () {
      // 4s estimate against a 3s target with tolerance 1.2 => limit 3.6s.
      final validator = _validator(video: _videoConfig(seconds: 3));
      expect(
        validator.validate(_validScript()),
        contains(startsWith('estimated duration')),
      );
    });
  });

  group('banned openers', () {
    test('rejects a banned opener regardless of case', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Did you know tigers roar. They also swim.',
        scenes: [
          _scene(0, 'Did you know tigers roar.'),
          _scene(1, 'They also swim.'),
        ],
      ).withDerivedTimings(2.0);

      expect(
        _validator().validate(script),
        contains(startsWith('narration opens with the banned phrase')),
      );
    });
  });

  test('rejects a blank scene description', () {
    final script = Script(
      id: 1,
      ideaId: 1,
      title: 'T',
      narration: 'Tigers cannot purr properly. They roar at rivals.',
      scenes: [
        _scene(0, 'Tigers cannot purr properly.', description: '   '),
        _scene(1, 'They roar at rivals.'),
      ],
    ).withDerivedTimings(2.0);

    expect(
      _validator().validate(script),
      contains(startsWith('scene 0 has an empty description')),
    );
  });

  test('reports every problem at once, not just the first', () {
    final script = Script(
      id: 1,
      ideaId: 1,
      title: 'T',
      narration: 'Did you know tigers roar.',
      scenes: [_scene(0, 'Did you know tigers roar.', queries: ['x'])],
    ).withDerivedTimings(2.0);

    // banned opener + scene count + query count
    expect(_validator().validate(script).length, greaterThanOrEqualTo(3));
  });
}
```

- [ ] **Step 2: Run the test and verify it fails**

Run: `dart test test/script_validator_test.dart`
Expected: FAIL — `Undefined name 'ScriptValidator'`.

- [ ] **Step 3: Create `lib/src/scripts/script_validator.dart`**

```dart
import '../config/app_config.dart';
import '../models/script.dart';

/// Checks a generated script against the rules that later stages depend on.
///
/// Returns every problem it finds rather than the first, so a corrective
/// retry can address all of them in one go.
class ScriptValidator {
  ScriptValidator({required this.scripts, required this.video});

  final ScriptsConfig scripts;
  final VideoConfig video;

  /// Stock libraries match poorly on long phrases.
  static const maxQueryWords = 8;

  List<String> validate(Script script) {
    final problems = <String>[];

    if (script.narration.trim().isEmpty) {
      problems.add('narration is empty');
      return problems; // Nothing else can be meaningfully checked.
    }

    _checkCoverage(script, problems);
    _checkSceneCount(script, problems);
    _checkScenes(script, problems);
    _checkDuration(script, problems);
    _checkOpener(script, problems);

    return problems;
  }

  /// The load-bearing rule: the words a scene claims to cover must be the
  /// words the voice will actually read.
  void _checkCoverage(Script script, List<String> problems) {
    final joined =
        normalizeWhitespace(script.scenes.map((s) => s.text).join(' '));
    final expected = normalizeWhitespace(script.narration);

    if (joined != expected) {
      problems.add(
        'scene text does not reconstruct the narration exactly — '
        'scenes must split the narration verbatim, without rewording, '
        'dropping or repeating any part of it',
      );
    }
  }

  void _checkSceneCount(Script script, List<String> problems) {
    final count = script.scenes.length;
    if (count < scripts.minScenes || count > scripts.maxScenes) {
      problems.add(
        'scene count is $count, expected between ${scripts.minScenes} '
        'and ${scripts.maxScenes}',
      );
    }
  }

  void _checkScenes(Script script, List<String> problems) {
    for (final scene in script.scenes) {
      if (scene.description.trim().isEmpty) {
        problems.add('scene ${scene.index} has an empty description');
      }

      final queries = scene.searchQueries
          .where((query) => query.trim().isNotEmpty)
          .toList();

      if (queries.length < scripts.minQueriesPerScene ||
          queries.length > scripts.maxQueriesPerScene) {
        problems.add(
          'scene ${scene.index} has ${queries.length} search queries, '
          'expected between ${scripts.minQueriesPerScene} and '
          '${scripts.maxQueriesPerScene}',
        );
      }

      for (final query in queries) {
        if (Script.wordCount(query) > maxQueryWords) {
          problems.add(
            'scene ${scene.index} has a search query longer than '
            '$maxQueryWords words: "$query"',
          );
        }
      }
    }
  }

  void _checkDuration(Script script, List<String> problems) {
    final limit = video.durationSeconds * scripts.durationTolerance;
    if (script.estimatedSeconds > limit) {
      problems.add(
        'estimated duration is ${script.estimatedSeconds.toStringAsFixed(1)}s, '
        'above the ${limit.toStringAsFixed(1)}s limit for a '
        '${video.durationSeconds}s video — make the narration shorter',
      );
    }
  }

  void _checkOpener(Script script, List<String> problems) {
    final opening = script.narration.trimLeft().toLowerCase();
    for (final banned in scripts.bannedOpeners) {
      if (opening.startsWith(banned)) {
        problems.add('narration opens with the banned phrase "$banned"');
      }
    }
  }

  static String normalizeWhitespace(String text) =>
      text.trim().replaceAll(RegExp(r'\s+'), ' ');
}
```

- [ ] **Step 4: Export from the barrel file**

In `lib/shorts_factory.dart`:

```dart
export 'src/scripts/script_validator.dart';
```

- [ ] **Step 5: Run the tests and verify they pass**

Run: `dart test test/script_validator_test.dart`
Expected: PASS, 13 tests.

- [ ] **Step 6: Checkpoint**

Run: `dart analyze && dart test`
Expected: "No issues found!" and all tests passing.

---

### Task 4: Prompts and response schema

**Files:**
- Create: `lib/src/scripts/script_prompts.dart`
- Modify: `lib/shorts_factory.dart`
- Test: `test/script_prompts_test.dart` (create)

**Interfaces:**
- Consumes: `Idea` (existing), `AppConfig`/`ScriptsConfig` (Task 1).
- Produces: `ScriptPrompts.system({required String language, required int durationSeconds})`, `ScriptPrompts.forIdea({required Idea idea, required String topic, required int durationSeconds, required ScriptsConfig scripts})`, `ScriptPrompts.correction({required String previousPrompt, required List<String> problems})`, `ScriptPrompts.schema()`.

- [ ] **Step 1: Write the failing test**

Create `test/script_prompts_test.dart`:

```dart
import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

Idea _idea() => Idea(
      id: 4,
      title: 'Tigers have striped skin',
      hook: 'Shave a tiger and the stripes stay.',
      concept: 'The pattern is in the skin, not only the fur.',
      viralScore: 80,
      curiosityScore: 80,
      shareabilityScore: 70,
      visualPotential: 90,
    );

ScriptsConfig _scriptsConfig() => ScriptsConfig(
      minScenes: 3,
      maxScenes: 6,
      minQueriesPerScene: 2,
      maxQueriesPerScene: 5,
      wordsPerSecond: 2.6,
      durationTolerance: 1.2,
      bannedOpeners: const ['hello everyone', 'did you know'],
    );

void main() {
  group('schema', () {
    test('is a closed object requiring narration and scenes', () {
      final schema = ScriptPrompts.schema();

      expect(schema['additionalProperties'], isFalse);
      expect(schema['required'], containsAll(['narration', 'scenes']));
    });

    test('constrains footage_type with an enum', () {
      final schema = ScriptPrompts.schema();
      final properties = schema['properties'] as Map<String, dynamic>;
      final scenes = properties['scenes'] as Map<String, dynamic>;
      final item = scenes['items'] as Map<String, dynamic>;
      final itemProps = item['properties'] as Map<String, dynamic>;
      final footage = itemProps['footage_type'] as Map<String, dynamic>;

      expect(footage['enum'], Scene.footageTypes);
      expect(item['additionalProperties'], isFalse);
    });

    test('uses no unsupported schema keywords', () {
      // The API rejects length and range constraints; those rules live in
      // ScriptValidator instead.
      final encoded = ScriptPrompts.schema().toString();
      expect(encoded, isNot(contains('minItems')));
      expect(encoded, isNot(contains('maxItems')));
      expect(encoded, isNot(contains('minLength')));
    });
  });

  group('forIdea', () {
    test('includes the idea, topic and scene range', () {
      final prompt = ScriptPrompts.forIdea(
        idea: _idea(),
        topic: 'Interesting facts about tigers',
        durationSeconds: 25,
        scripts: _scriptsConfig(),
      );

      expect(prompt, contains('Tigers have striped skin'));
      expect(prompt, contains('Interesting facts about tigers'));
      expect(prompt, contains('25'));
      expect(prompt, contains('3'));
      expect(prompt, contains('6'));
    });

    test('lists the banned openers', () {
      final prompt = ScriptPrompts.forIdea(
        idea: _idea(),
        topic: 'T',
        durationSeconds: 25,
        scripts: _scriptsConfig(),
      );

      expect(prompt.toLowerCase(), contains('did you know'));
    });
  });

  test('correction restates the original prompt and every problem', () {
    final correction = ScriptPrompts.correction(
      previousPrompt: 'ORIGINAL PROMPT BODY',
      problems: ['scene count is 1, expected between 3 and 6', 'blah blah'],
    );

    expect(correction, contains('ORIGINAL PROMPT BODY'));
    expect(correction, contains('scene count is 1'));
    expect(correction, contains('blah blah'));
  });

  test('system prompt mentions the required narrative shape', () {
    final system = ScriptPrompts.system(language: 'English', durationSeconds: 25);

    expect(system, contains('HOOK'));
    expect(system, contains('PAYOFF'));
    expect(system, contains('English'));
  });
}
```

- [ ] **Step 2: Run the test and verify it fails**

Run: `dart test test/script_prompts_test.dart`
Expected: FAIL — `Undefined name 'ScriptPrompts'`.

- [ ] **Step 3: Create `lib/src/scripts/script_prompts.dart`**

```dart
import '../config/app_config.dart';
import '../models/idea.dart';
import '../models/script.dart';

/// Prompt and schema construction for the script stage. Nothing here is
/// topic-specific: the topic and the idea arrive as data.
class ScriptPrompts {
  const ScriptPrompts._();

  static String system({
    required String language,
    required int durationSeconds,
  }) =>
      '''
You write narration for faceless short-form videos assembled from stock
footage, and you plan the visuals for each line as you write it.

Structure every script as:
  HOOK       — one sentence that opens a curiosity gap immediately
  INFORMATION — the substance, in plain language
  PAYOFF     — the surprise the hook promised
  CTA        — optional, only if it genuinely fits

The first two seconds decide whether the video is watched. The hook must
work on someone who has no idea what the video is about and no reason to
care yet.

Rules:
- Target roughly $durationSeconds seconds when read aloud at a natural pace.
- Write for the ear, not the page: short sentences, no subordinate clauses
  stacked on top of each other, no words a narrator would stumble over.
- Do not invent statistics, records, dates or studies.
- Split the narration into visual scenes. Each scene's "text" field must be
  an exact, verbatim fragment of the narration — copy the words, do not
  reword them. Concatenating every scene's text in order must reproduce the
  narration exactly.
- For each scene, describe what should be on screen and give search queries
  that a stock footage library would actually match. Short, concrete, visual:
  "tiger walking jungle" works; "the concept of solitude in nature" does not.
- Write the narration in $language.''';

  static String forIdea({
    required Idea idea,
    required String topic,
    required int durationSeconds,
    required ScriptsConfig scripts,
  }) {
    final buffer = StringBuffer()
      ..writeln('Topic: $topic')
      ..writeln()
      ..writeln('Idea to turn into a script:')
      ..writeln('  title:   ${idea.title}')
      ..writeln('  hook:    ${idea.hook}')
      ..writeln('  concept: ${idea.concept}')
      ..writeln()
      ..writeln('Write the narration for a $durationSeconds second video, '
          'then split it into between ${scripts.minScenes} and '
          '${scripts.maxScenes} visual scenes.')
      ..writeln()
      ..writeln('Each scene needs:')
      ..writeln('- text: the exact fragment of the narration it covers')
      ..writeln('- description: what is on screen')
      ..writeln('- footage_type: one of ${Scene.footageTypes.join(", ")}')
      ..writeln('- search_queries: between ${scripts.minQueriesPerScene} and '
          '${scripts.maxQueriesPerScene} stock search phrases, '
          'at most 8 words each')
      ..writeln()
      ..writeln('The narration must not begin with any of these phrases:');

    for (final banned in scripts.bannedOpeners) {
      buffer.writeln('- "$banned"');
    }

    return buffer.toString();
  }

  /// Rebuilds the request with the validator's complaints attached, so the
  /// retry fixes the specific defects instead of rolling the dice again.
  static String correction({
    required String previousPrompt,
    required List<String> problems,
  }) {
    final buffer = StringBuffer(previousPrompt)
      ..writeln()
      ..writeln('Your previous attempt was rejected for these reasons:');

    for (final problem in problems) {
      buffer.writeln('- $problem');
    }

    buffer
      ..writeln()
      ..writeln('Write the script again, fixing every point above. '
          'Pay particular attention to copying narration fragments into '
          'scene text verbatim.');

    return buffer.toString();
  }

  /// Response schema. Restricted to the keywords the API accepts: no
  /// `minItems`/`maxItems`/length constraints — those rules are enforced by
  /// ScriptValidator.
  static Map<String, dynamic> schema() => {
        'type': 'object',
        'properties': {
          'narration': {'type': 'string'},
          'scenes': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'text': {'type': 'string'},
                'description': {'type': 'string'},
                'footage_type': {
                  'type': 'string',
                  'enum': Scene.footageTypes,
                },
                'search_queries': {
                  'type': 'array',
                  'items': {'type': 'string'},
                },
              },
              'required': [
                'text',
                'description',
                'footage_type',
                'search_queries',
              ],
              'additionalProperties': false,
            },
          },
        },
        'required': ['narration', 'scenes'],
        'additionalProperties': false,
      };
}
```

- [ ] **Step 4: Export from the barrel file**

```dart
export 'src/scripts/script_prompts.dart';
```

- [ ] **Step 5: Run the tests and verify they pass**

Run: `dart test test/script_prompts_test.dart`
Expected: PASS, 7 tests.

- [ ] **Step 6: Checkpoint**

Run: `dart analyze && dart test`
Expected: "No issues found!" and all tests passing.

---

### Task 5: Mock provider returns scripts

**Files:**
- Modify: `lib/src/llm/mock_provider.dart`
- Test: `test/mock_provider_test.dart` (create)

**Interfaces:**
- Consumes: `LlmRequest`, `LlmResult` (existing); `ScriptPrompts.schema()` (Task 4).
- Produces: no new public API — `MockProvider.generateJson` gains script support, dispatching on whether the requested schema's top-level properties contain `scenes`.

- [ ] **Step 1: Write the failing test**

Create `test/mock_provider_test.dart`:

```dart
import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

void main() {
  test('returns ideas for an ideas schema', () async {
    final result = await MockProvider().generateJson(LlmRequest(
      system: 's',
      prompt: 'Generate exactly 7 short-form video ideas',
      jsonSchema: IdeaPrompts.schema(),
      maxTokens: 1000,
    ));

    expect(result.json['ideas'], isA<List<dynamic>>());
    expect((result.json['ideas'] as List).length, 7);
  });

  test('returns a script for a script schema', () async {
    final result = await MockProvider().generateJson(LlmRequest(
      system: 's',
      prompt: 'Write the narration for a 25 second video, then split it into '
          'between 3 and 6 visual scenes.',
      jsonSchema: ScriptPrompts.schema(),
      maxTokens: 1000,
    ));

    expect(result.json['narration'], isA<String>());
    expect(result.json['scenes'], isA<List<dynamic>>());
  });

  test('mock scripts reconstruct their own narration exactly', () async {
    final result = await MockProvider().generateJson(LlmRequest(
      system: 's',
      prompt: 'between 3 and 6 visual scenes',
      jsonSchema: ScriptPrompts.schema(),
      maxTokens: 1000,
    ));

    final narration = result.json['narration'] as String;
    final scenes = (result.json['scenes'] as List)
        .cast<Map<String, dynamic>>()
        .map((scene) => scene['text'] as String)
        .join(' ');

    expect(
      ScriptValidator.normalizeWhitespace(scenes),
      ScriptValidator.normalizeWhitespace(narration),
    );
  });

  test('mock scenes carry a valid footage type and queries', () async {
    final result = await MockProvider().generateJson(LlmRequest(
      system: 's',
      prompt: 'between 3 and 6 visual scenes',
      jsonSchema: ScriptPrompts.schema(),
      maxTokens: 1000,
    ));

    for (final raw in result.json['scenes'] as List) {
      final scene = raw as Map<String, dynamic>;
      expect(Scene.footageTypes, contains(scene['footage_type']));
      expect((scene['search_queries'] as List).length, inInclusiveRange(2, 5));
    }
  });
}
```

- [ ] **Step 2: Run the test and verify it fails**

Run: `dart test test/mock_provider_test.dart`
Expected: FAIL — the script-schema call returns an `ideas` key, so `narration` is null.

- [ ] **Step 3: Add schema dispatch to `MockProvider`**

Replace the body of `generateJson` with:

```dart
  @override
  Future<LlmResult> generateJson(LlmRequest request) async {
    // Simulate a little latency so progress output looks realistic.
    await Future<void>.delayed(const Duration(milliseconds: 120));

    final properties =
        request.jsonSchema['properties'] as Map<String, dynamic>? ?? const {};

    final json = properties.containsKey('scenes')
        ? _script(request.prompt)
        : _ideas(request.prompt);

    return LlmResult(json: json, usage: const LlmUsage());
  }
```

Move the existing idea generation into `_ideas`, and add `_script`:

```dart
  Map<String, dynamic> _ideas(String prompt) {
    final match = RegExp(r'Generate exactly (\d+)').firstMatch(prompt);
    final count = int.tryParse(match?.group(1) ?? '') ?? 10;

    final ideas = List.generate(count, (_) {
      _counter++;
      final subject = _subjects[_counter % _subjects.length];
      final angle = _angles[(_counter ~/ _subjects.length) % _angles.length];
      return {
        'title': 'Mock $_counter: $subject $angle',
        'hook': 'Nobody expects what happens when $subject $angle.',
        'concept': 'Placeholder concept #$_counter about $subject, generated '
            'offline by MockProvider so the pipeline can be tested without '
            'an API key.',
        'estimated_viral_score': 50 + _random.nextInt(50),
        'curiosity_score': 50 + _random.nextInt(50),
        'shareability_score': 40 + _random.nextInt(60),
        'visual_potential': 40 + _random.nextInt(60),
      };
    });

    return {'ideas': ideas};
  }

  /// Builds narration from whole sentences, then hands each sentence to a
  /// scene — so the mock satisfies the same coverage invariant the validator
  /// enforces on real output.
  Map<String, dynamic> _script(String prompt) {
    _counter++;
    final subject = _subjects[_counter % _subjects.length];

    final sentences = [
      'Something about $subject is not what it appears to be.',
      'For years the obvious explanation went unquestioned.',
      'Then a closer look showed the opposite was true.',
      'That is why $subject still surprises people today.',
    ];

    final scenes = <Map<String, dynamic>>[];
    for (var i = 0; i < sentences.length; i++) {
      scenes.add({
        'text': sentences[i],
        'description': 'Placeholder visual $i showing $subject',
        'footage_type': Scene.footageTypes[i % Scene.footageTypes.length],
        'search_queries': ['$subject closeup', '$subject wide shot'],
      });
    }

    return {'narration': sentences.join(' '), 'scenes': scenes};
  }
```

Add the import at the top of the file:

```dart
import '../models/script.dart';
```

- [ ] **Step 4: Run the tests and verify they pass**

Run: `dart test test/mock_provider_test.dart`
Expected: PASS, 4 tests.

- [ ] **Step 5: Checkpoint**

Run: `dart analyze && dart test`
Expected: "No issues found!" and all tests passing.

---

### Task 6: Script generator

**Files:**
- Create: `lib/src/scripts/script_generator.dart`
- Modify: `lib/shorts_factory.dart`
- Test: `test/script_generator_test.dart` (create)

**Interfaces:**
- Consumes: `LlmProvider`, `LlmRequest`, `LlmResult`, `LlmUsage` (existing); `AppConfig` (Task 1); `Script`, `Scene` (Task 2); `ScriptValidator` (Task 3); `ScriptPrompts` (Task 4); `Logger`, `withRetry`, `PermanentFailure` (existing); `Idea` (existing).
- Produces:
  - `SkippedIdea({required int ideaId, required String title, required List<String> reasons})` with `toJson()`.
  - `ScriptGenerationResult({required List<Script> scripts, required List<SkippedIdea> skipped, required LlmUsage usage})`.
  - `ScriptGenerator({required AppConfig config, required LlmProvider llm, required Logger log})` with `Future<ScriptGenerationResult> generate(List<Idea> ideas)`.

- [ ] **Step 1: Write the failing test**

Create `test/script_generator_test.dart`:

```dart
import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// Returns canned replies in order, recording every prompt it was given.
class _FakeProvider implements LlmProvider {
  _FakeProvider(this.replies);

  final List<Map<String, dynamic>> replies;
  final List<String> prompts = [];
  int _call = 0;

  @override
  String get id => 'fake';

  @override
  String get displayName => 'Fake';

  @override
  bool get isPaid => false;

  @override
  Future<void> ensureReady() async {}

  @override
  Future<LlmResult> generateJson(LlmRequest request) async {
    prompts.add(request.prompt);
    final reply = replies[_call.clamp(0, replies.length - 1)];
    _call++;
    return LlmResult(json: reply, usage: const LlmUsage(outputTokens: 10));
  }

  @override
  void close() {}
}

Map<String, dynamic> _goodReply() => {
      'narration': 'Tigers cannot purr properly. They roar at rivals instead.',
      'scenes': [
        {
          'text': 'Tigers cannot purr properly.',
          'description': 'close-up of a tiger',
          'footage_type': 'wildlife',
          'search_queries': ['tiger close up', 'tiger face'],
        },
        {
          'text': 'They roar at rivals instead.',
          'description': 'tiger roaring',
          'footage_type': 'wildlife',
          'search_queries': ['tiger roaring', 'tiger jungle'],
        },
      ],
    };

/// Scene text is paraphrased, so the coverage rule must reject it.
Map<String, dynamic> _badReply() => {
      'narration': 'Tigers cannot purr properly. They roar at rivals instead.',
      'scenes': [
        {
          'text': 'Tigers are unable to purr.',
          'description': 'close-up of a tiger',
          'footage_type': 'wildlife',
          'search_queries': ['tiger close up', 'tiger face'],
        },
        {
          'text': 'They roar at rivals instead.',
          'description': 'tiger roaring',
          'footage_type': 'wildlife',
          'search_queries': ['tiger roaring', 'tiger jungle'],
        },
      ],
    };

Idea _idea(int id) => Idea(
      id: id,
      title: 'Idea $id',
      hook: 'Hook $id',
      concept: 'Concept $id',
      viralScore: 80,
      curiosityScore: 80,
      shareabilityScore: 80,
      visualPotential: 80,
    );

AppConfig _config() => AppConfig(
      topic: 'Tigers',
      language: 'English',
      ideas: IdeasConfig(
        numberOfIdeas: 10,
        batchSize: 10,
        numberOfSelectedIdeas: 10,
        duplicateThreshold: 0.6,
        weights: ScoreWeights(
          viral: 0.30,
          curiosity: 0.30,
          shareability: 0.20,
          visual: 0.20,
        ),
      ),
      video: VideoConfig(durationSeconds: 25, resolution: '1080x1920', fps: 30),
      scripts: ScriptsConfig(
        minScenes: 2,
        maxScenes: 6,
        minQueriesPerScene: 2,
        maxQueriesPerScene: 5,
        wordsPerSecond: 2.6,
        durationTolerance: 1.2,
        bannedOpeners: const ['hello everyone'],
      ),
      llm: LlmConfig(
        provider: 'fake',
        claudeModel: 'claude-opus-5',
        ollamaModel: 'llama3.1:8b',
        ollamaHost: 'http://localhost:11434',
        maxTokens: 4000,
        effort: 'low',
      ),
      network: NetworkConfig(
        retryCount: 2,
        timeout: const Duration(seconds: 30),
      ),
    );

ScriptGenerator _generator(_FakeProvider provider) => ScriptGenerator(
      config: _config(),
      llm: provider,
      log: Logger(minLevel: LogLevel.error, useColor: false),
    );

void main() {
  test('produces one script per idea when every reply is valid', () async {
    final provider = _FakeProvider([_goodReply()]);
    final result = await _generator(provider).generate([_idea(1), _idea(2)]);

    expect(result.scripts.length, 2);
    expect(result.skipped, isEmpty);
    expect(result.scripts.map((s) => s.ideaId), [1, 2]);
    expect(result.scripts.map((s) => s.id), [1, 2]);
  });

  test('derives timings and the hook', () async {
    final provider = _FakeProvider([_goodReply()]);
    final result = await _generator(provider).generate([_idea(1)]);

    final script = result.scripts.single;
    expect(script.hook, 'Tigers cannot purr properly.');
    expect(script.estimatedSeconds, greaterThan(0));
    expect(script.scenes.first.estimatedStart, 0);
    expect(script.scenes.last.estimatedEnd,
        closeTo(script.estimatedSeconds, 0.01));
  });

  test('retries once with the validator problems attached', () async {
    final provider = _FakeProvider([_badReply(), _goodReply()]);
    final result = await _generator(provider).generate([_idea(1)]);

    expect(result.scripts.length, 1);
    expect(provider.prompts.length, 2);
    expect(provider.prompts[1], contains('previous attempt was rejected'));
    expect(provider.prompts[1], contains('does not reconstruct the narration'));
  });

  test('skips the idea after a second failure, and keeps going', () async {
    final provider = _FakeProvider([_badReply()]);
    final result = await _generator(provider).generate([_idea(1), _idea(2)]);

    expect(result.scripts, isEmpty);
    expect(result.skipped.length, 2);
    expect(result.skipped.first.ideaId, 1);
    expect(result.skipped.first.reasons, isNotEmpty);
    // Two ideas x (first attempt + one retry) = 4 calls.
    expect(provider.prompts.length, 4);
  });

  test('accumulates usage across calls', () async {
    final provider = _FakeProvider([_goodReply()]);
    final result = await _generator(provider).generate([_idea(1), _idea(2)]);

    expect(result.usage.outputTokens, 20);
  });
}
```

- [ ] **Step 2: Run the test and verify it fails**

Run: `dart test test/script_generator_test.dart`
Expected: FAIL — `Undefined name 'ScriptGenerator'`.

- [ ] **Step 3: Create `lib/src/scripts/script_generator.dart`**

```dart
import '../config/app_config.dart';
import '../core/logger.dart';
import '../core/retry.dart';
import '../llm/llm_provider.dart';
import '../models/idea.dart';
import '../models/script.dart';
import 'script_prompts.dart';
import 'script_validator.dart';

/// An idea that produced no usable script. Recorded in the output so a
/// missing script is visible rather than silently absent.
class SkippedIdea {
  SkippedIdea({
    required this.ideaId,
    required this.title,
    required this.reasons,
  });

  final int ideaId;
  final String title;
  final List<String> reasons;

  Map<String, dynamic> toJson() => {
        'idea_id': ideaId,
        'title': title,
        'reasons': reasons,
      };
}

class ScriptGenerationResult {
  ScriptGenerationResult({
    required this.scripts,
    required this.skipped,
    required this.usage,
  });

  final List<Script> scripts;
  final List<SkippedIdea> skipped;
  final LlmUsage usage;
}

/// Turns selected ideas into validated scripts, one API call per idea.
///
/// A script that fails validation is regenerated once with the specific
/// problems fed back. Validation failures are prompt problems, not transient
/// network problems, so a third identical attempt would only cost money —
/// network-level retries stay the responsibility of [withRetry].
class ScriptGenerator {
  ScriptGenerator({
    required this.config,
    required this.llm,
    required this.log,
  });

  final AppConfig config;
  final LlmProvider llm;
  final Logger log;

  Future<ScriptGenerationResult> generate(List<Idea> ideas) async {
    final validator = ScriptValidator(
      scripts: config.scripts,
      video: config.video,
    );

    final scripts = <Script>[];
    final skipped = <SkippedIdea>[];
    var usage = const LlmUsage();

    for (var i = 0; i < ideas.length; i++) {
      final idea = ideas[i];
      log.info('Script ${i + 1}/${ideas.length} — "${idea.title}"');

      final basePrompt = ScriptPrompts.forIdea(
        idea: idea,
        topic: config.topic,
        durationSeconds: config.video.durationSeconds,
        scripts: config.scripts,
      );

      var prompt = basePrompt;
      List<String> problems = const [];
      Script? accepted;

      for (var attempt = 1; attempt <= 2; attempt++) {
        final LlmResult result;
        try {
          result = await withRetry(
            () => llm.generateJson(
              LlmRequest(
                system: ScriptPrompts.system(
                  language: config.language,
                  durationSeconds: config.video.durationSeconds,
                ),
                prompt: prompt,
                jsonSchema: ScriptPrompts.schema(),
                maxTokens: config.llm.maxTokens,
              ),
            ),
            maxAttempts: config.network.retryCount,
            log: log,
            label: 'script for idea ${idea.id}',
          );
        } on PermanentFailure catch (e) {
          problems = ['request failed: ${e.message}'];
          log.error('Idea ${idea.id}: ${e.message}');
          if (_isFatal(e.message)) {
            log.error('This error will repeat for every idea — stopping.');
            skipped.add(SkippedIdea(
              ideaId: idea.id,
              title: idea.title,
              reasons: problems,
            ));
            return ScriptGenerationResult(
              scripts: scripts,
              skipped: skipped,
              usage: usage,
            );
          }
          break;
        }

        usage = usage + result.usage;

        final candidate = _buildScript(
          json: result.json,
          idea: idea,
          id: scripts.length + 1,
        );

        if (candidate == null) {
          problems = ['response did not contain a usable narration or scenes'];
        } else {
          problems = validator.validate(candidate);
          if (problems.isEmpty) {
            accepted = candidate;
            break;
          }
        }

        if (attempt == 1) {
          log.warn('Idea ${idea.id} attempt 1 rejected: '
              '${problems.join("; ")}');
          prompt = ScriptPrompts.correction(
            previousPrompt: basePrompt,
            problems: problems,
          );
        }
      }

      if (accepted != null) {
        scripts.add(accepted);
        log.debug('Idea ${idea.id} accepted '
            '(${accepted.scenes.length} scenes, '
            '${accepted.estimatedSeconds.toStringAsFixed(1)}s)');
      } else {
        log.warn('Idea ${idea.id} skipped: ${problems.join("; ")}');
        skipped.add(SkippedIdea(
          ideaId: idea.id,
          title: idea.title,
          reasons: problems,
        ));
      }
    }

    return ScriptGenerationResult(
      scripts: scripts,
      skipped: skipped,
      usage: usage,
    );
  }

  Script? _buildScript({
    required Map<String, dynamic> json,
    required Idea idea,
    required int id,
  }) {
    final narration = json['narration']?.toString().trim() ?? '';
    final rawScenes = json['scenes'];
    if (narration.isEmpty || rawScenes is! List || rawScenes.isEmpty) {
      return null;
    }

    final scenes = <Scene>[];
    for (final node in rawScenes) {
      final scene = Scene.tryParse(node, index: scenes.length);
      if (scene != null) scenes.add(scene);
    }
    if (scenes.isEmpty) return null;

    return Script(
      id: id,
      ideaId: idea.id,
      title: idea.title,
      narration: narration,
      scenes: scenes,
    ).withDerivedTimings(config.scripts.wordsPerSecond);
  }

  static bool _isFatal(String message) {
    final lower = message.toLowerCase();
    return lower.contains('api key') ||
        lower.contains('not found') ||
        lower.contains('rejected the request');
  }
}
```

- [ ] **Step 4: Export from the barrel file**

```dart
export 'src/scripts/script_generator.dart';
```

- [ ] **Step 5: Run the tests and verify they pass**

Run: `dart test test/script_generator_test.dart`
Expected: PASS, 5 tests.

- [ ] **Step 6: Checkpoint**

Run: `dart analyze && dart test`
Expected: "No issues found!" and all tests passing.

---

### Task 7: Pipeline integration

**Files:**
- Modify: `lib/src/core/paths.dart`
- Modify: `lib/src/cli/runner.dart`
- Modify: `README.md`
- Test: `test/paths_test.dart` (create), plus a manual end-to-end run

**Interfaces:**
- Consumes: everything from Tasks 1–6.
- Produces: `ProjectPaths.rawScriptsFile`, `ProjectPaths.scriptsFile`; a `--generate-scripts` CLI flag; a scripts line in `--status`.

- [ ] **Step 1: Write the failing test**

Create `test/paths_test.dart`:

```dart
import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

void main() {
  final paths = ProjectPaths('/tmp/project');

  test('script checkpoints live under output/state', () {
    expect(paths.rawScriptsFile, '/tmp/project/output/state/scripts.json');
  });

  test('final scripts live under output/metadata', () {
    expect(paths.scriptsFile, '/tmp/project/output/metadata/scripts.json');
  });
}
```

- [ ] **Step 2: Run the test and verify it fails**

Run: `dart test test/paths_test.dart`
Expected: FAIL — `The getter 'rawScriptsFile' isn't defined`.

- [ ] **Step 3: Add the paths**

In `lib/src/core/paths.dart`, after `selectedIdeasFile`:

```dart
  /// Generated scripts — the resume checkpoint for the scripts stage.
  String get rawScriptsFile => p.join(stateDir, 'scripts.json');

  /// Validated scripts — input for the footage stage.
  String get scriptsFile => p.join(metadataDir, 'scripts.json');
```

- [ ] **Step 4: Run the test and verify it passes**

Run: `dart test test/paths_test.dart`
Expected: PASS, 2 tests.

- [ ] **Step 5: Add the CLI flag**

In `_buildParser()` in `lib/src/cli/runner.dart`, after the `generate-ideas` flag:

```dart
      ..addFlag(
        'generate-scripts',
        negatable: false,
        help: 'Run only the script generation stage.',
      )
```

Update `_usage` to document it:

```
  dart run :shorts_factory --generate-scripts   Generate scripts from selected ideas
```

- [ ] **Step 6: Add the stage to the run flow**

In `run()`, replace the block that currently follows `_runIdeasStage` with:

```dart
      final onlyIdeas = args.flag('generate-ideas');
      final onlyScripts = args.flag('generate-scripts');
      final runAll = !onlyIdeas && !onlyScripts;

      if (runAll || onlyIdeas) {
        await _runIdeasStage(config, llm, log, force: args.flag('force'));
      }
      if (runAll || onlyScripts) {
        await _runScriptsStage(config, llm, log, force: args.flag('force'));
      }

      if (runAll) {
        log.say('');
        log.say('Stages after script generation are not implemented yet.');
        log.say('Next up: stock footage search and download.');
      }
      return ExitCodes.ok;
```

- [ ] **Step 7: Implement the stage**

Add to `Runner`, beside `_runIdeasStage`:

```dart
  Future<void> _runScriptsStage(
    AppConfig config,
    LlmProvider llm,
    Logger log, {
    required bool force,
  }) async {
    final ideas = _loadSelectedIdeas();
    if (ideas == null || ideas.isEmpty) {
      throw PermanentFailure(
        'No selected ideas found. Run the ideas stage first: '
        'dart run :shorts_factory --generate-ideas',
      );
    }

    // Same guard as the ideas stage: a mock test run must not feed
    // placeholder scripts into a real one.
    final existing = force
        ? <int, Script>{}
        : _loadScripts(topic: config.topic, provider: llm.id, log: log);

    final missing =
        ideas.where((idea) => !existing.containsKey(idea.id)).toList();

    if (missing.isEmpty) {
      log.info('Resuming: all ${existing.length} scripts already generated. '
          'Use --force to regenerate.');
    } else {
      if (existing.isNotEmpty) {
        log.info('Resuming: ${existing.length} script(s) already done, '
            '${missing.length} to generate.');
      }

      final result = await ScriptGenerator(
        config: config,
        llm: llm,
        log: log,
      ).generate(missing);

      for (final script in result.scripts) {
        existing[script.ideaId] = script;
      }

      log.info('Generated ${result.scripts.length} script(s), '
          'skipped ${result.skipped.length} (usage: ${result.usage})');

      _writeScripts(
        config: config,
        llm: llm,
        scripts: existing,
        skipped: result.skipped,
      );
    }

    log.say('');
    log.say('Scripts:');
    for (final script in existing.values) {
      log.say('  ${script.id.toString().padLeft(2)}. ${script.title}');
      log.say('      ${script.scenes.length} scenes, '
          '~${script.estimatedSeconds.toStringAsFixed(1)}s');
    }
    log.say('');
    log.say('Saved:');
    log.say('  scripts -> ${paths.scriptsFile}');
  }

  List<Idea>? _loadSelectedIdeas() {
    final decoded = readJsonFile(paths.selectedIdeasFile);
    if (decoded is! Map) return null;

    final list = decoded['ideas'];
    if (list is! List) return null;

    return list.whereType<Map<String, dynamic>>().map(Idea.fromJson).toList();
  }

  Map<int, Script> _loadScripts({
    required String topic,
    required String provider,
    required Logger log,
  }) {
    final decoded = readJsonFile(paths.rawScriptsFile);
    if (decoded is! Map) return {};

    if (decoded['topic'] != topic || decoded['provider'] != provider) {
      log.info('Saved scripts came from a different topic or provider — '
          'regenerating.');
      return {};
    }

    final list = decoded['scripts'];
    if (list is! List) return {};

    final scripts = <int, Script>{};
    for (final node in list.whereType<Map<String, dynamic>>()) {
      final script = Script.fromJson(node);
      scripts[script.ideaId] = script;
    }
    return scripts;
  }

  void _writeScripts({
    required AppConfig config,
    required LlmProvider llm,
    required Map<int, Script> scripts,
    required List<SkippedIdea> skipped,
  }) {
    // Renumber so ids stay contiguous no matter which ideas were skipped.
    final ordered = scripts.values.toList()
      ..sort((a, b) => a.ideaId.compareTo(b.ideaId));
    final renumbered = <Script>[];
    for (var i = 0; i < ordered.length; i++) {
      renumbered.add(ordered[i].copyWith(id: i + 1));
    }

    final payload = {
      'topic': config.topic,
      'language': config.language,
      'provider': llm.id,
      'generated_at': DateTime.now().toIso8601String(),
      'count': renumbered.length,
      'scripts': renumbered.map((script) => script.toJson()).toList(),
      'skipped': skipped.map((entry) => entry.toJson()).toList(),
    };

    writeJsonFile(paths.rawScriptsFile, payload);
    writeJsonFile(paths.scriptsFile, payload);
  }
```

Add the imports `../models/script.dart` and `../scripts/script_generator.dart` at the top of `runner.dart`.

- [ ] **Step 8: Add the status line**

In `_printStatus`, replace the scripts placeholder line:

```dart
    final scripts = readJsonFile(paths.scriptsFile);
```

```dart
    log.say('  [${scripts == null ? " " : "x"}] scripts generated'
        '${scripts is Map ? "  (${scripts["count"]} scripts, "
            "${(scripts["skipped"] as List?)?.length ?? 0} skipped)" : ""}');
```

- [ ] **Step 9: Run the full offline pipeline**

Run:

```bash
dart run :shorts_factory --provider mock --count 20 --force
```

Expected: the ideas stage runs, then the scripts stage; both `output/metadata/ideas_selected.json` and `output/metadata/scripts.json` exist; every script reports 3–6 scenes and a duration under 30s; `skipped` is empty.

- [ ] **Step 10: Verify resume works across both stages**

Run the same command again **without** `--force`.
Expected: "Resuming" appears for both stages and no API calls are made.

- [ ] **Step 11: Update the README**

- Mark stage 2 done in the pipeline table.
- Add `--generate-scripts` to the Running section.
- Add `output/metadata/scripts.json` to the Output section, with an example of one script including a scene.
- Add the `scripts:` block to the Configuration section.
- Update the cost table with the stage-2 figures from the spec.

- [ ] **Step 12: Checkpoint**

Run: `dart analyze && dart test`
Expected: "No issues found!" and all tests passing (approximately 40 across all files).

---

## Self-Review

**Spec coverage.** Every spec section maps to a task: data model → Task 2; LLM contract and schema → Task 4; validation rules → Task 3; timing model → Task 2 (`withDerivedTimings`) and Task 3 (duration rule); pipeline flow, resume and error handling → Tasks 6 and 7; configuration → Task 1; CLI → Task 7; mock dispatch → Task 5; testing → every task; the `skipped` array format → Tasks 6 and 7. The "no fact-checking" decision needs no task by construction.

**Placeholders.** None. Every code step contains the code to write; every test step contains the assertions.

**Type consistency.** `Scene.footageTypes` is defined once in Task 2 and consumed by Tasks 4 and 5. `ScriptValidator.normalizeWhitespace` is defined in Task 3 and used by the Task 5 test. `ScriptsConfig` field names are fixed in Task 1 and used unchanged in Tasks 3, 4 and 6. `Script.copyWith({int? id})` is defined in Task 2 and used for renumbering in Task 7. `SkippedIdea.toJson()` is defined in Task 6 and consumed in Task 7.

One deliberate deviation from the standard workflow: no commit steps, because this project is not under version control at the owner's request. Each task ends with `dart analyze && dart test` instead.
