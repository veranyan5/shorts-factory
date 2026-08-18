import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../batch/batch_decisions.dart';
import '../batch/batch_reader.dart';
import '../config/app_config.dart';
import '../core/env.dart';
import '../core/json_io.dart';
import '../core/keep_awake.dart';
import '../core/logger.dart';
import '../core/paths.dart';
import '../core/retry.dart';
import '../ideas/idea_deduplicator.dart';
import '../ideas/idea_generator.dart';
import '../facts/fact_checker.dart';
import '../ideas/idea_selector.dart';
import '../ideas/subject_fields.dart';
import '../long/long_writer.dart';
import '../ideas/topic_history.dart';
import '../ideas/topic_suggester.dart';
import '../llm/llm_factory.dart';
import '../llm/llm_provider.dart';
import '../footage/clip_selector.dart';
import '../footage/pexels_client.dart';
import '../footage/footage_plan.dart';
import '../footage/footage_scout.dart';
import '../footage/pixabay_client.dart';
import '../footage/query_rewriter.dart';
import '../models/idea.dart';
import '../models/script.dart';
import '../models/youtube_metadata.dart';
import '../publish/handoff.dart';
import '../publish/metadata_generator.dart';
import '../publish/publish_schedule.dart';
import '../publish/review.dart';
import '../publish/youtube_auth.dart';
import '../publish/youtube_uploader.dart';
import '../render/short_builder.dart';
import '../scripts/script_generator.dart';
import '../render/ffmpeg.dart';
import '../voice/tts_factory.dart';

/// Exit codes so the CLI is usable from scripts and cron.
class ExitCodes {
  static const ok = 0;
  static const usageError = 64;
  static const configError = 78;
  static const runtimeError = 70;
}

class Runner {
  Runner({ProjectPaths? paths})
      : paths = paths ?? ProjectPaths.fromCurrentDirectory();

  final ProjectPaths paths;

  Future<int> run(List<String> arguments) async {
    final parser = _buildParser();

    final ArgResults args;
    try {
      args = parser.parse(arguments);
    } on FormatException catch (e) {
      stderr.writeln('Error: ${e.message}\n');
      stdout.writeln(_usage(parser));
      return ExitCodes.usageError;
    }

    if (args.flag('help')) {
      stdout.writeln(_usage(parser));
      return ExitCodes.ok;
    }

    paths.ensureDirectories();

    final log = Logger(
      minLevel: args.flag('verbose') ? LogLevel.debug : LogLevel.info,
      logFile: File(paths.logFileFor(DateTime.now())),
    );

    // Not final: --auto-topic replaces the subject once a provider exists to
    // choose one, and everything downstream must see the chosen subject.
    AppConfig config;
    try {
      config = _applyOverrides(AppConfig.load(paths.configFile), args);
    } on ConfigException catch (e) {
      log.error(e.message);
      return ExitCodes.configError;
    }

    final env = Env.load(paths.envFile);

    if (args.flag('status')) {
      _printStatus(config, log);
      return ExitCodes.ok;
    }

    if (args.flag('youtube-login')) {
      final auth = YoutubeAuth(
        clientId: env['GOOGLE_CLIENT_ID'] ?? '',
        clientSecret: env['GOOGLE_CLIENT_SECRET'] ?? '',
        tokenFile: paths.youtubeTokenFile,
        log: log,
      );
      try {
        await auth.signIn();
        return ExitCodes.ok;
      } on PermanentFailure catch (e) {
        log.error(e.message);
        return ExitCodes.configError;
      } finally {
        auth.close();
      }
    }

    if (args.flag('long-video')) {
      try {
        return await _runLongVideoStage(config, env, args, log);
      } on MissingEnvKeyException catch (e) {
        log.error(e.toString());
        return ExitCodes.configError;
      } on PermanentFailure catch (e) {
        log.error(e.message);
        return ExitCodes.runtimeError;
      }
    }

    if (args.flag('check-footage') || args.flag('retry-footage')) {
      await _runFootageCheckStage(config, env, log,
          onlyFailed: args.flag('retry-footage'));
      return ExitCodes.ok;
    }

    if (args.flag('hand-off')) {
      await _runHandoffStage(log, videoDir: args.option('videos'));
      return ExitCodes.ok;
    }

    if (args.flag('upload-sheet')) {
      _writeUploadSheet(log, videoDir: args.option('videos'));
      return ExitCodes.ok;
    }

    final marked = args.option('mark-published');
    if (marked != null) {
      try {
        _markPublishedByHand(marked, log);
        return ExitCodes.ok;
      } on PermanentFailure catch (e) {
        log.error(e.message);
        return ExitCodes.runtimeError;
      }
    }

    if (args.flag('publish')) {
      try {
        await _runPublishStage(
          config,
          env,
          log,
          videoDir: args.option('videos'),
          privacy: args.option('privacy') ?? 'private',
          waitForSlot: args.flag('wait'),
          pace: _paceFrom(args.option('pace')),
          maxUploads: _maxUploadsFrom(args.option('max-uploads')),
          publishNow: args.flag('now'),
        );
        return ExitCodes.ok;
      } on PermanentFailure catch (e) {
        log.error(e.message);
        return ExitCodes.runtimeError;
      }
    }

    // Reviewing touches no API at all.
    if (args.flag('review')) {
      try {
        await _runReviewStage(log,
            force: args.flag('force'), videoDir: args.option('videos'));
        return ExitCodes.ok;
      } on PermanentFailure catch (e) {
        log.error(e.message);
        return ExitCodes.runtimeError;
      }
    }

    // The video stage reads scripts from disk and never calls the LLM, so it
    // runs before a provider is created — no API key needed to render.
    if (args.flag('make-video')) {
      try {
        await _runVideoStage(config, env, log,
            scriptId: args.option('script'),
            voiceProvider: args.option('voice'),
            renderAll: args.flag('all'),
            force: args.flag('force'));
        return ExitCodes.ok;
      } on MissingEnvKeyException catch (e) {
        log.error(e.toString());
        return ExitCodes.configError;
      } on PermanentFailure catch (e) {
        log.error(e.message);
        return ExitCodes.runtimeError;
      }
    }

    final llm = createLlmProvider(config, env);

    try {
      await llm.ensureReady();

      // Whether this run will invent ideas, which is what decides where the
      // subject comes from: a run that only writes scripts must take the
      // subject from the batch it is writing for.
      final generatesIdeas = args.flag('generate-ideas') ||
          (!args.flag('generate-scripts') && !args.flag('generate-metadata'));
      var choseFields = false;

      // Resolved before the banner, so the banner states the subject the run
      // will actually use. Printing the configured one first and replacing it
      // later reads as the flag having been ignored.
      //
      // A batch spread across fields chooses them here. No model is asked:
      // the pool is fixed and the rotation is arithmetic, and a subject
      // chosen by a model was exactly what produced ten videos about one
      // shop's fixtures.
      // A subject given by hand wins: --topic is how someone says what this
      // particular batch is to be about, and spreading it across fields would
      // throw that away without saying so.
      if (config.ideas.oneFieldPerVideo &&
          generatesIdeas &&
          args.option('topic') == null) {
        final fields = SubjectFields.pick(
          count: config.ideas.numberOfSelectedIdeas,
          history: TopicHistory.load(paths.topicHistoryFile),
        );
        config = config.copyWith(topic: SubjectFields.label(fields));
        choseFields = true;
        log.info('This batch covers ${fields.length} fields, one video each: '
            '${fields.join(", ")}.');
      } else if (args.flag('auto-topic')) {
        final chosen = await TopicSuggester(
          llm: llm,
          log: log,
          maxTokens: config.llm.maxTokens,
        ).suggest(
          history: TopicHistory.load(paths.topicHistoryFile),
          audience: config.audience,
        );

        if (chosen == null) {
          log.error('Could not choose a subject on its own. Give one with '
              '--topic "…", or set it in config.yaml.');
          return ExitCodes.runtimeError;
        }
        config = config.copyWith(topic: chosen);
      }

      // Stages after the ideas stage work on a batch that already exists, and
      // that batch carries its own subject. Reading it from the config file
      // instead was wrong twice over: the banner announced a subject the run
      // was not using, and the resume guards compared saved work against it
      // and regenerated everything they thought belonged to another batch.
      if (!args.flag('generate-ideas') && !choseFields) {
        final batchTopic = _batchTopic();
        if (batchTopic != null && batchTopic != config.topic) {
          config = config.copyWith(topic: batchTopic);
        }
      }

      _printBanner(config, llm, log);

      final onlyIdeas = args.flag('generate-ideas');
      final onlyScripts = args.flag('generate-scripts');
      final onlyMetadata = args.flag('generate-metadata');
      final runAll = !onlyIdeas && !onlyScripts && !onlyMetadata;

      if (runAll || onlyIdeas) {
        await _runIdeasStage(config, llm, log, force: args.flag('force'));
      }
      if (runAll || onlyScripts) {
        await _runScriptsStage(config, llm, env, log,
            force: args.flag('force'));
      }
      if (runAll || onlyMetadata) {
        await _runMetadataStage(config, llm, log,
            force: args.flag('force'));
      }

      if (runAll) {
        log.say('');
        log.say('Scripts and upload metadata are ready. Render with:');
        log.say('  dart run :shorts_factory --make-video --all');
      }
      return ExitCodes.ok;
    } on MissingEnvKeyException catch (e) {
      log.error(e.toString());
      return ExitCodes.configError;
    } on PermanentFailure catch (e) {
      log.error(e.message);
      return ExitCodes.runtimeError;
    } finally {
      llm.close();
    }
  }

  /// Moves a finished batch out of the way before a new one overwrites it.
  ///
  /// Generating with a new topic, or with --force, replaces scripts.json,
  /// the metadata and every rendered file. Losing a batch that way is easy
  /// and irreversible, so the previous one is filed under its own topic
  /// instead of being destroyed.
  void _archivePreviousBatch(Logger log, {required String newTopic}) {
    final decoded = readJsonFile(paths.scriptsFile);
    if (decoded is! Map) return;

    final oldTopic = decoded['topic']?.toString() ?? 'batch';
    final videos = Directory(paths.finalDir).existsSync()
        ? Directory(paths.finalDir)
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.mp4'))
            .toList()
        : <File>[];

    // Nothing worth keeping if the previous run never rendered anything.
    if (videos.isEmpty && oldTopic == newTopic) return;

    final stamp = DateTime.now().toIso8601String().substring(0, 10);
    final slug = ProjectPaths.safeFileName(oldTopic, maxLength: 60)
        .toLowerCase()
        .replaceAll(' ', '-');
    var target = p.join(paths.archiveDir, '$stamp-$slug');
    var suffix = 2;
    while (Directory(target).existsSync()) {
      target = p.join(paths.archiveDir, '$stamp-$slug-$suffix');
      suffix++;
    }
    Directory(target).createSync(recursive: true);

    // These are *moved*, not copied. Script ids restart at 1 in every batch,
    // so a leftover file makes the next batch's #1 collide with the last
    // one's: metadata would resume as "already written", and published.json
    // would mark a brand-new video as already uploaded and silently skip it.
    for (final name in BatchDecisions.batchMetadataFiles) {
      final file = File(p.join(paths.metadataDir, name));
      if (file.existsSync()) file.renameSync(p.join(target, name));
    }
    // footage_plan.json belongs to its batch as much as the scripts do. Left
    // behind, its entries are read as belonging to the new batch: script ids
    // restart, so an old plan decides whether a new script can be shown, and
    // the listing shows one video's title against another's number.
    for (final name in BatchDecisions.batchStateFiles) {
      final file = File(p.join(paths.stateDir, name));
      if (file.existsSync()) file.renameSync(p.join(target, 'state-$name'));
    }
    for (final video in videos) {
      video.renameSync(p.join(target, video.uri.pathSegments.last));
    }
    if (Directory(paths.draftsDir).existsSync()) {
      Directory(paths.draftsDir).renameSync(p.join(target, 'drafts'));
      Directory(paths.draftsDir).createSync(recursive: true);
    }

    log.info('Archived the previous batch ("$oldTopic", '
        '${videos.length} video(s)) to $target');
  }

  // --- Stages ---------------------------------------------------------------

  Future<void> _runIdeasStage(
    AppConfig localConfig,
    LlmProvider llm,
    Logger log, {
    required bool force,
  }) async {
    final history = TopicHistory.load(paths.topicHistoryFile);

    final config = localConfig;
    _archivePreviousBatch(log, newTopic: config.topic);
    if (history.covers(config.topic)) {
      log.warn('This topic was used before. Ideas already published are '
          'excluded, but a fresh topic gives the model more room.');
    }
    if (!history.isEmpty) {
      log.info('Avoiding ${history.recentTitles().length} title(s) from '
          '${history.runs.length} earlier batch(es).');
    }

    // Resume only when the checkpoint was produced for the same topic by the
    // same provider — otherwise a `--provider mock` test run would silently
    // feed placeholder ideas into a real Claude run.
    final existing = force
        ? null
        : _loadRawIdeas(topic: config.topic, provider: llm.id, log: log);

    List<Idea> rawIdeas;
    if (existing != null && existing.length >= config.ideas.numberOfIdeas) {
      log.info('Resuming: found ${existing.length} ideas in '
          '${paths.rawIdeasFile}. Use --force to regenerate.');
      rawIdeas = existing;
    } else {
      final started = DateTime.now();
      final result = await IdeaGenerator(
        config: config,
        llm: llm,
        log: log,
        previousTitles: history.recentTitles(),
        fields: config.ideas.oneFieldPerVideo
            ? SubjectFields.parse(config.topic)
            : const [],
      ).generate();

      rawIdeas = result.ideas;
      final elapsed = DateTime.now().difference(started);

      if (rawIdeas.isEmpty) {
        throw PermanentFailure(
          'No ideas were generated. Check the log above for the cause.',
        );
      }

      writeJsonFile(paths.rawIdeasFile, {
        'topic': config.topic,
        'language': config.language,
        'provider': llm.id,
        'generated_at': DateTime.now().toIso8601String(),
        'count': rawIdeas.length,
        'ideas': rawIdeas.map((idea) => idea.toJson()).toList(),
      });

      log.info('Generated ${rawIdeas.length} ideas in '
          '${elapsed.inSeconds}s '
          '(${result.failedBatches} failed batch(es), usage: ${result.usage})');
    }

    final selection = IdeaSelector(config.ideas).select(rawIdeas);

    // Word overlap has already dropped the retitled repeats. What it cannot
    // reach is the same video written in different words, which is how three
    // ideas about one crosswalk button once survived a batch of ten — so the
    // shortlist is read once before anything is written against it.
    final deduped = await IdeaDeduplicator(
      llm: llm,
      log: log,
      maxTokens: config.llm.maxTokens,
    ).deduplicate(selection.selected);

    writeJsonFile(paths.selectedIdeasFile, {
      'topic': config.topic,
      'language': config.language,
      'provider': llm.id,
      'selected_at': DateTime.now().toIso8601String(),
      'considered': rawIdeas.length,
      'duplicates_removed': selection.duplicatesRemoved +
          (selection.selected.length - deduped.length),
      'count': deduped.length,
      'ideas': deduped.map((idea) => idea.toJson()).toList(),
    });

    // Recorded here rather than after rendering: what must not be repeated is
    // the idea, and by this point it is fixed. A run abandoned later would
    // otherwise leave its ideas free to come back next time.
    history
        .withRun(TopicRun(
          topic: config.topic,
          at: DateTime.now(),
          titles: deduped.map((idea) => idea.title).toList(),
        ))
        .save(paths.topicHistoryFile);

    log.info('Removed ${selection.duplicatesRemoved} near-duplicate idea(s).');
    log.say('');
    log.say('Top ${deduped.length} ideas:');
    for (final idea in deduped) {
      log.say('  ${idea.id.toString().padLeft(2)}. '
          '[${idea.finalScore.toStringAsFixed(1)}] ${idea.title}');
      log.say('      hook: "${idea.hook}"');
    }
    log.say('');
    log.say('Saved:');
    log.say('  all ideas  -> ${paths.rawIdeasFile}');
    log.say('  selected   -> ${paths.selectedIdeasFile}');
    log.say('  history    -> ${paths.topicHistoryFile}');
  }

  List<Idea>? _loadRawIdeas({
    required String topic,
    required String provider,
    required Logger log,
  }) {
    final decoded = readJsonFile(paths.rawIdeasFile);
    if (decoded is! Map) return null;

    if (decoded['topic'] != topic) {
      log.info('Saved ideas are for a different topic '
          '("${decoded["topic"]}") — regenerating.');
      return null;
    }
    if (decoded['provider'] != provider) {
      log.info('Saved ideas came from provider "${decoded["provider"]}", '
          'now using "$provider" — regenerating.');
      return null;
    }

    final list = decoded['ideas'];
    if (list is! List || list.isEmpty) return null;

    return list.whereType<Map<String, dynamic>>().map(Idea.fromJson).toList();
  }

  Future<void> _runScriptsStage(
    AppConfig config,
    LlmProvider llm,
    Env env,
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

      final checkerLlm = createFactCheckProvider(config, env);
      if (checkerLlm != null) {
        log.info('Fact checking with ${checkerLlm.displayName}.');
      }

      final ScriptGenerationResult result;
      try {
        result = await ScriptGenerator(
          config: config,
          llm: llm,
          log: log,
          factChecker: checkerLlm == null
              ? null
              : FactChecker(llm: checkerLlm, log: log),
        ).generate(missing);
      } finally {
        checkerLlm?.close();
      }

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

  Future<void> _runMetadataStage(
    AppConfig config,
    LlmProvider llm,
    Logger log, {
    bool force = false,
  }) async {
    final scripts = _loadScriptsForRender();
    if (scripts.isEmpty) {
      throw PermanentFailure(
        'No scripts found. Run the script stage first: '
        'dart run :shorts_factory --generate-scripts',
      );
    }

    // Resume, like the ideas and scripts stages: an outage that took out two
    // of ten videos must not cost a full regeneration of the other eight.
    // Belt and braces against the collision above: an entry for a script
    // that is not in this batch is left over from an older one.
    final ids = scripts.map((s) => s.id).toSet();
    final existing = force
        ? <int, YoutubeMetadata>{}
        : (_loadExistingMetadata()..removeWhere((id, _) => !ids.contains(id)));

    final missing = scripts.where((s) => !existing.containsKey(s.id)).toList();

    if (missing.isEmpty) {
      log.info('Resuming: all ${existing.length} videos already have '
          'metadata. Delete ${paths.youtubeMetadataFile} to redo them.');
    } else if (existing.isNotEmpty) {
      log.info('Resuming: ${existing.length} done, '
          '${missing.length} still to write.');
    }

    final result = await MetadataGenerator(
      config: config,
      llm: llm,
      log: log,
    ).generate(missing);

    for (final entry in result.metadata) {
      existing[entry.scriptId] = entry;
    }

    // An outage must not replace good metadata with an empty file.
    if (existing.isEmpty) {
      throw PermanentFailure(
        'No metadata was generated — every request failed. Nothing was '
        'written; rerun with --generate-metadata once the API recovers.',
      );
    }

    // The topic of record is the one the scripts were written for — a later
    // run without the same --topic override must not relabel them.
    final scriptsFile = readJsonFile(paths.scriptsFile);
    final topic = scriptsFile is Map
        ? scriptsFile['topic']?.toString() ?? config.topic
        : config.topic;

    final ordered = existing.values.toList()
      ..sort((a, b) => a.scriptId.compareTo(b.scriptId));

    writeJsonFile(paths.youtubeMetadataFile, {
      'topic': topic,
      'audience': config.audience,
      'generated_at': DateTime.now().toIso8601String(),
      'count': ordered.length,
      'videos': ordered.map((m) => m.toJson()).toList(),
    });

    log.info('Wrote metadata for ${ordered.length} video(s), '
        '${result.metadata.length} new (usage: ${result.usage})');
    if (ordered.length < scripts.length) {
      log.warn('${scripts.length - ordered.length} video(s) still without '
          'metadata — rerun --generate-metadata to fill them.');
    }
    log.say('');
    for (final entry in ordered) {
      log.say('  #${entry.scriptId}  ${entry.title}');
    }
    log.say('');
    log.say('Saved:');
    log.say('  metadata -> ${paths.youtubeMetadataFile}');
    _writeUploadSheet(log);
  }

  /// Records videos put up through the website, so the API never duplicates
  /// them.
  void _markPublishedByHand(String ids, Logger log) {
    final metadata = _loadExistingMetadata();
    final published = YoutubeUploader.load(paths.publishedFile);

    final wanted = ids
        .split(',')
        .map((id) => int.tryParse(id.trim()))
        .whereType<int>()
        .toList();

    if (wanted.isEmpty) {
      throw PermanentFailure('Give ids like: --mark-published 7,8,9');
    }

    final results = Map<int, PublishedVideo>.from(published);
    for (final id in wanted) {
      final entry = metadata[id];
      if (entry == null) {
        log.warn('#$id is not in this batch, skipping.');
        continue;
      }
      final record = PublishedVideo(
        scriptId: id,
        videoId: '',
        title: entry.title,
        privacyStatus: 'unknown',
        uploadedAt: DateTime.now(),
        manual: true,
      );
      results[id] = record;
      YoutubeUploader.appendHistory(paths.uploadHistoryFile, record);
      log.info('#$id marked as uploaded by hand: ${entry.title}');
    }

    _writePublished(results);
    log.say('');
    log.say('Saved: ${paths.publishedFile}');
    _writeUploadSheet(log);
  }

  /// Uploads what the review approved, and nothing else.
  Future<void> _runPublishStage(
    AppConfig config,
    Env env,
    Logger log, {
    String? videoDir,
    required String privacy,
    bool waitForSlot = false,
    Duration? pace,
    int? maxUploads,
    bool publishNow = false,
  }) async {
    final metadata = _loadExistingMetadata();
    final approvals = ReviewSession.load(paths.approvalsFile);
    final published = YoutubeUploader.load(paths.publishedFile);

    if (approvals.isEmpty) {
      throw PermanentFailure(
        'Nothing has been approved yet. Run --review first.',
      );
    }

    final queue = approvals.values
        .where((a) => a.approved)
        .where((a) => !published.containsKey(a.scriptId))
        .map((a) => metadata[a.scriptId])
        .whereType<YoutubeMetadata>()
        .toList()
      ..sort((a, b) => a.scriptId.compareTo(b.scriptId));

    if (queue.isEmpty) {
      log.info('Everything approved has already been uploaded.');
      return;
    }

    // Two different limits, counted two different ways. The API quota resets
    // at midnight Pacific and is not spent by uploads made through the
    // website; the channel's own limit rolls continuously and counts those
    // too. It is the second one that stops a batch in practice.
    final history = YoutubeUploader.loadHistory(paths.uploadHistoryFile);
    final channelLimit =
        YoutubeUploader.observedChannelLimit(paths.uploadHistoryFile);
    final inWindow = YoutubeUploader.uploadsInLastDay(history).length;
    final freesAt = YoutubeUploader.nextFreeSlot(history, limit: channelLimit);

    log.info('$inWindow upload(s) in the last 24 hours; the channel last '
        'allowed $channelLimit.');

    if (freesAt != null) {
      log.warn('The channel is full for now. The next place opens at '
          '${_clock(freesAt.toLocal())} (in ${_howLong(freesAt)}).');
      if (!waitForSlot) {
        log.say('');
        log.say('Wait for it with --publish --wait, or put them up by hand '
            'with --hand-off.');
        return;
      }
    }

    final alreadyToday = YoutubeUploader.uploadedToday(history);
    if (alreadyToday >= YoutubeUploader.dailyUploadLimit) {
      log.warn('$alreadyToday upload(s) have also spent API quota since '
          'midnight Pacific, and the allowance covers '
          '${YoutubeUploader.dailyUploadLimit} — trying anyway, since the '
          'project may have been granted more.');
    }

    // Capped so a scheduled run does a little and exits, instead of holding
    // the machine for hours. Several short runs an hour apart are also the
    // least burst-like way to empty a queue, which is what the channel limit
    // rewards.
    final todo = maxUploads == null || maxUploads >= queue.length
        ? queue
        : queue.take(maxUploads).toList();
    if (todo.length < queue.length) {
      log.info('Uploading ${todo.length} of ${queue.length} this run; the '
          'rest wait for the next one.');
    }

    final auth = YoutubeAuth(
      clientId: env['GOOGLE_CLIENT_ID'] ?? '',
      clientSecret: env['GOOGLE_CLIENT_SECRET'] ?? '',
      tokenFile: paths.youtubeTokenFile,
      log: log,
    );
    final uploader = YoutubeUploader(
      auth: auth,
      log: log,
      privacyStatus: privacy,
    );

    // Assigned before the first upload so the whole batch lands on a known
    // set of times, rather than drifting with however long each one takes.
    // A scheduled publish time and an immediate one are the same setting:
    // YouTube only accepts publishAt on a private video, so asking for slots
    // and asking for public are contradictory. --now says which wins,
    // without having to edit the config the window also reads.
    final schedule = config.schedule.enabled && !publishNow
        ? PublishSchedule.parse(config.schedule.slots)
        : const PublishSchedule([]);
    if (publishNow && config.schedule.enabled) {
      log.info('Ignoring the configured slots: --now means these go live as '
          'they upload.');
    }
    if (schedule.isEmpty && privacy == 'public') {
      log.info('These go public the moment each one finishes uploading.');
    }
    final slots = schedule.nextSlots(todo.length, from: DateTime.now());
    if (slots.isNotEmpty) {
      log.info('Scheduling ${slots.length} video(s); the first goes live at '
          '${slots.first}.');
    }

    // A paced or waiting run is mostly spent deliberately idle, and this
    // machine sleeps after a minute of it.
    final awake = (pace != null || waitForSlot)
        ? await KeepAwake.hold(log, because: 'until the queue is done')
        : null;

    final results = Map<int, PublishedVideo>.from(published);
    try {
      for (var i = 0; i < todo.length; i++) {
        final entry = todo[i];
        final path = _findVideo(entry.scriptId, entry.title, videoDir);
        if (path == null) {
          log.warn('#${entry.scriptId}: file not found, skipping.');
          continue;
        }

        log.info('[${i + 1}/${todo.length}] uploading "${entry.title}"');
        try {
          final video = await withRetry(
            () => uploader.upload(
              metadata: entry,
              videoPath: path,
              publishAt: i < slots.length ? slots[i] : null,
            ),
            maxAttempts: 3,
            log: log,
            label: 'upload of #${entry.scriptId}',
          );
          results[video.scriptId] = video;
          YoutubeUploader.appendHistory(paths.uploadHistoryFile, video);
          log.info('  -> ${video.url}  (${video.privacyStatus})');

          // Save after each one: an interrupted batch must not re-upload
          // what already went up.
          _writePublished(results);

          // Paced on purpose. Seventeen videos went up inside an hour and the
          // channel then refused the eighteenth: the limit is tighter on
          // bursts, and a batch fired as fast as the network allows is the
          // most burst-like thing this pipeline does. Spreading them costs
          // nothing but wall-clock time, which is being spent waiting either
          // way.
          if (pace != null && i < todo.length - 1) {
            log.info('Pausing ${pace.inMinutes} minute(s) before the next '
                'one, so the batch does not go up as a burst.');
            // Against the wall clock rather than a timer: a timer stops
            // advancing while the Mac is asleep, so a lid closed mid-pause
            // would add the whole gap again on waking.
            await _sleepUntil(DateTime.now().add(pace), log);
          }
        } on PermanentFailure catch (e) {
          log.error('#${entry.scriptId} failed: ${e.message}');

          // Matched on what the refusal means rather than on a word in its
          // text: the channel-limit message contains "quota" only to say
          // that the quota is not what went wrong.
          if (YoutubeUploader.isChannelLimit(e.message)) {
            // Being refused is the one moment the real ceiling is visible.
            YoutubeUploader.recordLimitRefusal(paths.uploadHistoryFile);

            final again = YoutubeUploader.nextFreeSlot(
              YoutubeUploader.loadHistory(paths.uploadHistoryFile),
              limit: YoutubeUploader
                  .observedChannelLimit(paths.uploadHistoryFile),
            );
            if (again == null) break;

            log.warn('The next place opens at ${_clock(again.toLocal())} '
                '(in ${_howLong(again)}).');
            if (!waitForSlot) break;

            await _sleepUntil(again, log);
            i--; // This one never went up, so it is still first in the queue.
            continue;
          }

          // Anything else would fail the same way for every remaining video
          // and each attempt costs a round trip.
          if (e.message.contains('quota')) break;
        }
      }
    } finally {
      awake?.release();
      uploader.close();
      auth.close();
    }

    final leftovers =
        queue.where((e) => !results.containsKey(e.scriptId)).toList();
    final fresh = results.length - published.length;
    log.say('');
    log.say('Uploaded $fresh video(s):');
    for (final video
        in results.values.where((v) => !published.containsKey(v.scriptId))) {
      log.say('  ${video.url}');
      log.say('    ${video.title}');
    }
    if (leftovers.isNotEmpty) {
      log.say('');
      log.say('${leftovers.length} did not go up. Upload these by hand — '
          'dart run :shorts_factory --hand-off — or record them afterwards '
          'so they are not published twice:');
      for (final entry in leftovers) {
        final path = _findVideo(entry.scriptId, entry.title, videoDir);
        log.say('  #${entry.scriptId}  ${entry.title}');
        if (path != null) log.say('      $path');
      }
      log.say('');
      log.say('  dart run :shorts_factory --mark-published '
          '${leftovers.map((e) => e.scriptId).join(",")}');
    }
    if (results.values.any((v) => v.privacyStatus == 'private')) {
      log.say('');
      log.say('Uploads are private. An API project that has not passed '
          "Google's audit cannot publish publicly — open each video in "
          'Studio to change that:');
      log.say('  https://studio.youtube.com/channel/videos');
    }
    log.say('');
    log.say('Saved: ${paths.publishedFile}');
  }

  /// Reads --max-uploads, refusing a value that would mean "none".
  static int? _maxUploadsFrom(String? raw) {
    if (raw == null) return null;
    final count = int.tryParse(raw.trim());
    if (count == null || count < 1) {
      throw ConfigException('--max-uploads must be a positive whole number.');
    }
    return count;
  }

  /// Reads --pace, ignoring anything that is not a positive number of
  /// minutes: a mistyped pace must not silently mean "no pause at all".
  static Duration? _paceFrom(String? raw) {
    if (raw == null) return null;
    final minutes = int.tryParse(raw.trim());
    if (minutes == null || minutes < 1) {
      throw ConfigException('--pace must be a positive number of minutes.');
    }
    return Duration(minutes: minutes);
  }

  /// A clock time, for a message about when to come back.
  static String _clock(DateTime local) {
    String two(int n) => n.toString().padLeft(2, '0');
    final today = DateTime.now();
    final sameDay = local.year == today.year &&
        local.month == today.month &&
        local.day == today.day;
    final time = '${two(local.hour)}:${two(local.minute)}';
    return sameDay ? time : '$time on ${two(local.day)}.${two(local.month)}';
  }

  /// How far off something is, in the largest unit that still says something.
  static String _howLong(DateTime moment) {
    final left = moment.difference(DateTime.now());
    if (left.inMinutes < 1) return 'under a minute';
    if (left.inMinutes < 90) return '${left.inMinutes} minutes';
    final hours = left.inHours;
    final minutes = left.inMinutes % 60;
    return minutes == 0 ? '$hours hours' : '${hours}h ${minutes}m';
  }

  /// Waits until [moment], saying so often enough that the run does not look
  /// hung, and rarely enough to be readable.
  Future<void> _sleepUntil(DateTime moment, Logger log) async {
    log.info('Waiting until ${_clock(moment.toLocal())}. '
        'Stop with Ctrl-C — nothing is lost, the uploads that went up are '
        'already recorded.');

    while (DateTime.now().isBefore(moment)) {
      final left = moment.difference(DateTime.now());
      final step = left < const Duration(minutes: 10)
          ? left + const Duration(seconds: 5)
          : const Duration(minutes: 10);
      await Future<void>.delayed(step);
      if (DateTime.now().isBefore(moment)) {
        log.info('Still waiting — ${_howLong(moment)} to go.');
      }
    }
  }

  /// Writes and renders one long horizontal video about a single thing.
  ///
  /// Deliberately its own path rather than a mode of the batch pipeline.
  /// Nothing it does is a batch: there is one video, it is not selected
  /// against nine others, it is not archived when the next one starts, and
  /// its subject is given rather than chosen. Threading a length and an
  /// orientation through the batch stages would have made every one of them
  /// answer a question it never has to ask.
  Future<int> _runLongVideoStage(
    AppConfig config,
    Env env,
    ArgResults args,
    Logger log,
  ) async {
    final subject = args.option('topic')?.trim() ?? '';
    if (subject.isEmpty) {
      log.error('Say what the video is about: '
          '--long-video --topic "the anchor".');
      return ExitCodes.usageError;
    }

    final minutes = double.tryParse(args.option('minutes') ?? '6') ?? 6;
    if (minutes < 1 || minutes > 30) {
      log.error('--minutes must be between 1 and 30.');
      return ExitCodes.usageError;
    }
    final seconds = (minutes * 60).round();

    // Horizontal by definition, whichever way round the shorts are shot: the
    // configured frame is reused so quality settings still track, turned on
    // its side.
    final long = config.video.width > config.video.height
        ? (config.video.width, config.video.height)
        : (config.video.height, config.video.width);

    // Resolved before a word is written: the voice's own reading speed is
    // what decides how many words six minutes is, and asking the config
    // instead produced a four minute video.
    final ffmpeg = await Ffmpeg.resolve();
    final tts = createTtsProvider(
      config: config,
      env: env,
      ffmpeg: ffmpeg,
      paths: paths,
    );
    await tts.ensureReady();

    final writingLlm = createLlmProvider(config, env);
    await writingLlm.ensureReady();

    log.say('');
    log.say('  Shorts Factory — long video');
    log.say('  subject : $subject');
    log.say('  length  : ${minutes.toStringAsFixed(0)} minutes '
        '(~${(seconds * tts.wordsPerSecond).round()} words at '
        '${tts.wordsPerSecond.toStringAsFixed(1)} words a second)');
    log.say('  frame   : ${long.$1}x${long.$2}');
    log.say('  voice   : ${tts.displayName}'
        '  [${tts.isPaid ? "PAID" : "FREE"}]');
    log.say('  ffmpeg  : ${ffmpeg.describe}');
    log.say('  model   : ${writingLlm.displayName}'
        '  [${writingLlm.isPaid ? "PAID" : "FREE"}]');

    final LongScript? written;
    try {
      written = await LongWriter(
        config: config,
        llm: writingLlm,
        log: log,
        wordsPerSecond: tts.wordsPerSecond,
      ).write(subject: subject, totalSeconds: seconds);
    } finally {
      writingLlm.close();
    }

    if (written == null) return ExitCodes.runtimeError;

    var script = written.script;

    final checker = createFactCheckProvider(config, env);
    if (checker != null) {
      await checker.ensureReady();
      try {
        final report = await FactChecker(
          llm: checker,
          log: log,
          maxTokens: config.llm.maxTokens,
        ).check(script);
        if (report.problems.isNotEmpty) {
          log.say('');
          log.warn('The fact check flagged ${report.problems.length} claim(s) '
              '— listen for these before publishing:');
          for (final problem in report.problems) {
            log.say('  - $problem');
          }
          script = script.copyWith(concerns: report.problems);
        }
      } finally {
        checker.close();
      }
    }

    Directory(paths.longDir).createSync(recursive: true);
    writeJsonFile(
      p.join(paths.longDir, 'script.json'),
      {
        'subject': written.outline.subject,
        'promise': written.outline.promise,
        'minutes': minutes,
        'sections': [
          for (final section in written.outline.sections)
            {'title': section.title, 'covers': section.covers},
        ],
        'script': script.toJson(),
      },
    );

    log.say('');

    final pexels = PexelsClient(
      apiKey: env.require(
        'PEXELS_API_KEY',
        hint: 'get a free key at https://www.pexels.com/api/',
      ),
      landscape: true,
    );
    final pixabayKey = env['PIXABAY_API_KEY'] ?? '';
    final pixabay = pixabayKey.isEmpty
        ? null
        : PixabayClient(apiKey: pixabayKey, landscape: true);

    LlmProvider? footageLlm;
    LlmClipSelector? selector;
    if (config.footage.llmSelection) {
      footageLlm = createFootageProvider(config, env);
      await footageLlm.ensureReady();
      selector = LlmClipSelector(
        llm: footageLlm,
        log: log,
        maxTokens: 1000,
        shortlistSize: config.footage.shortlistSize,
      );
    }

    final BuiltVideo built;
    try {
      built = await ShortBuilder(
        paths: paths,
        pexels: pexels,
        tts: tts,
        ffmpeg: ffmpeg,
        log: log,
        // Nothing is burned into the picture: a long video is watched with
        // sound, and the words ship beside it as a subtitle file instead.
        render: config.render.copyWith(subtitleStyle: 'none'),
        scout: FootageScout(
          pexels: pexels,
          log: log,
          pixabay: pixabay,
          selector: selector,
          landscape: true,
        ),
      ).build(
        script,
        outputPath: paths.longVideoFile(written.outline.subject),
        workDirOverride: paths.longWorkDir,
        width: long.$1,
        height: long.$2,
      );
    } finally {
      footageLlm?.close();
    }

    await _writeLongMetadata(
      config: config,
      env: env,
      log: log,
      script: script,
      written: written,
      built: built,
    );

    log.say('');
    log.say('Done in ${(built.seconds / 60).toStringAsFixed(1)} minutes of '
        'video:');
    log.say('  ${built.path}');
    return ExitCodes.ok;
  }

  /// Writes the title, description and chapter marks the long video is
  /// published with.
  ///
  /// Chapters are built from the measured scene lengths, never the estimate:
  /// the voice runs at its own pace, and a chapter list drifting by seconds
  /// per part is worse than none at all.
  Future<void> _writeLongMetadata({
    required AppConfig config,
    required Env env,
    required Logger log,
    required Script script,
    required LongScript written,
    required BuiltVideo built,
  }) async {
    final chapters = written.chaptersFrom(built.sceneSeconds);
    final llm = createLlmProvider(config, env);

    YoutubeMetadata? meta;
    try {
      await llm.ensureReady();
      final result = await MetadataGenerator(
        config: config,
        llm: llm,
        log: log,
        longForm: true,
      ).generate([script]);
      meta = result.metadata.firstOrNull;
    } on PermanentFailure catch (e) {
      // The video exists; only its packaging failed. Losing it over a title
      // would be absurd, so the outline's own words stand in.
      log.warn('Could not write the title and description: ${e.message}');
    } finally {
      llm.close();
    }

    final title = meta?.title ?? written.outline.subject;
    final description = StringBuffer(meta?.description ?? written.outline.promise)
      ..writeln()
      ..writeln()
      ..writeln('Chapters');
    for (final chapter in chapters) {
      description.writeln('${chapter.timestamp} ${chapter.title}');
    }
    if (meta != null && meta.hashtags.isNotEmpty) {
      description
        ..writeln()
        ..writeln(meta.hashtags.map((t) => '#$t').join(' '));
    }

    final sheet = StringBuffer()
      ..writeln('# $title')
      ..writeln()
      ..writeln('## Description')
      ..writeln()
      ..writeln(description.toString().trimRight())
      ..writeln()
      ..writeln('## Tags')
      ..writeln()
      ..writeln((meta?.hashtags ?? const <String>[]).join(', '))
      ..writeln()
      ..writeln('## Files')
      ..writeln()
      ..writeln('- ${built.path}')
      ..writeln('- ${built.path.replaceAll(RegExp(r"\.mp4$"), ".srt")}');

    if (script.concerns.isNotEmpty) {
      sheet
        ..writeln()
        ..writeln('## Listen for')
        ..writeln();
      for (final concern in script.concerns) {
        sheet.writeln('- $concern');
      }
    }

    final sheetPath = p.join(paths.longDir, 'upload.md');
    File(sheetPath).writeAsStringSync(sheet.toString());

    log.say('');
    log.say('  title   : $title');
    log.say('  chapters: ${chapters.length}');
    log.say('  upload  : $sheetPath');
  }

  /// Finds footage for every scene before a minute of encoding is spent.
  ///
  /// Rendering is the expensive step, and it is where an unshowable subject
  /// has always surfaced — after the fact, in a finished file with black or
  /// unrelated scenes. Searching first turns that into a cheap, early answer,
  /// and the plan it writes is what the render then uses, so the footage that
  /// was judged is the footage that appears.
  Future<void> _runFootageCheckStage(
    AppConfig config,
    Env env,
    Logger log, {
    bool onlyFailed = false,
  }) async {
    final allScripts = _loadScriptsForRender();
    final previous = FootagePlan.load(paths.footagePlanFile);
    final limit = config.footage.maxWeakScenes;

    // Searching again is worth doing because a failed search is not always a
    // statement about the footage: a library that has spent its hourly
    // allowance returns nothing for every query, and every scene it was asked
    // about looks unillustratable. The scripts that already passed are left
    // exactly as they are — re-picking their clips would spend requests to
    // change videos that were fine.
    final scripts = onlyFailed
        ? allScripts.where((script) {
            final plan = previous.forScript(script.id);
            return plan == null || !plan.isRenderable(maxWeakScenes: limit);
          }).toList()
        : allScripts;

    if (onlyFailed) {
      if (scripts.isEmpty) {
        log.say('Every script in this batch already has footage.');
        return;
      }
      log.info('Trying again for ${scripts.length} script(s) that could not '
          'be illustrated; leaving ${allScripts.length - scripts.length} '
          'alone.');
    }
    if (scripts.isEmpty) {
      throw PermanentFailure(
        'No scripts to check. Run --generate-scripts first.',
      );
    }

    final pexels = PexelsClient(
      apiKey: env.require(
        'PEXELS_API_KEY',
        hint: 'get a free key at https://www.pexels.com/api/',
      ),
    );
    final pixabayKey = env['PIXABAY_API_KEY'] ?? '';
    final pixabay =
        pixabayKey.isEmpty ? null : PixabayClient(apiKey: pixabayKey);

    LlmProvider? llm;
    LlmClipSelector? selector;
    if (config.footage.llmSelection) {
      llm = createFootageProvider(config, env);
      await llm.ensureReady();
      log.info('Choosing footage with ${llm.displayName}.');
      selector = LlmClipSelector(
        llm: llm,
        log: log,
        maxTokens: config.llm.maxTokens,
        shortlistSize: config.footage.shortlistSize,
      );
    }

    final scout = FootageScout(
      pexels: pexels,
      log: log,
      pixabay: pixabay,
      selector: selector,
    );

    // Only on a retry: on a first pass the queries have not been tried yet,
    // and rewriting them would be guessing at a failure that has not
    // happened.
    final rewriter = onlyFailed && llm != null
        ? QueryRewriter(llm: llm, log: log, maxTokens: config.llm.maxTokens)
        : null;

    final plans = <ScriptPlan>[];
    try {
      for (var i = 0; i < scripts.length; i++) {
        final script = scripts[i];
        log.info('[${i + 1}/${scripts.length}] #${script.id} '
            '"${script.title}"');

        // Claimed per script, not per batch: two videos may legitimately use
        // the same clip, but one video showing it twice reads as a mistake.
        final used = <String>{};
        final scenes = <ScenePlan>[];

        for (final scene in script.scenes) {
          // The voice has not been synthesized yet, so the estimate is what
          // there is. It only feeds the "long enough" bonus in scoring, which
          // a second either way does not change.
          final needed = scene.estimatedEnd - scene.estimatedStart;
          var found = await scout.find(
            scene,
            neededSeconds: needed <= 0 ? 5 : needed,
            usedClipIds: used,
          );

          // A scene the model rejected outright is usually a phrasing
          // problem, not a subject that cannot be filmed. The narration is
          // already written and paid for, so it is worth one more search
          // with different words before the script is given up.
          if (rewriter != null && (found.clip == null || found.modelRejected)) {
            final fresh = await rewriter.rewrite(
              scene: scene,
              reason: found.clip == null
                  ? 'Nothing was found at all.'
                  : 'The model judged every candidate unsuitable.',
            );

            if (fresh != null) {
              log.info('Scene ${scene.index}: trying '
                  '${fresh.map((q) => '"$q"').join(", ")}');
              final retried = await scout.find(
                scene.copyWith(searchQueries: fresh),
                neededSeconds: needed <= 0 ? 5 : needed,
                usedClipIds: used,
              );
              // Kept only if it is actually better; a second rejection is no
              // improvement on the first.
              if (retried.clip != null && !retried.modelRejected) {
                found = retried;
              }
            }
          }

          final chosen = found.clip;
          if (chosen == null) {
            scenes.add(ScenePlan.missing(scene.index));
            continue;
          }
          used.add(chosen.clip.key);
          scenes.add(ScenePlan(
            sceneIndex: scene.index,
            clipKey: chosen.clip.key,
            clipUrl: chosen.clip.url,
            slug: chosen.clip.slug,
            // A rejection means the model read every candidate and said none
            // illustrates the line. Something is still shown, but the scene
            // is not really covered, and scoring it as covered would hide
            // exactly what this stage exists to find.
            score: found.modelRejected ? 0 : chosen.score,
          ));
        }

        plans.add(ScriptPlan(scriptId: script.id, scenes: scenes));
      }
    } finally {
      pexels.close();
      pixabay?.close();
      llm?.close();
    }

    final mergedPlan =
        BatchDecisions.mergePlans(previous: previous, fresh: plans);
    final merged = mergedPlan.scripts;

    mergedPlan.save(paths.footagePlanFile);

    final renderable =
        merged.where((p) => p.isRenderable(maxWeakScenes: limit)).toList();
    final dropped =
        merged.where((p) => !p.isRenderable(maxWeakScenes: limit)).toList();

    log.say('');
    log.say('${renderable.length} of ${merged.length} script(s) can be shown.');
    for (final plan in merged) {
      final title = scripts
          .firstWhere((s) => s.id == plan.scriptId, orElse: () => scripts.first)
          .title;
      final weak = plan.weakScenes;
      final mark = weak.length <= limit ? ' ' : '!';
      log.say('  $mark #${plan.scriptId}  ${weak.length}/${plan.scenes.length}'
          ' weak scene(s)  $title');
    }

    if (dropped.isNotEmpty) {
      log.say('');
      log.say('These cannot be illustrated with stock footage. Drop them and '
          'render the rest:');
      log.say('  dart run :shorts_factory --make-video --all');
      log.say('Scripts marked ! are skipped automatically.');
    }

    log.say('');
    log.say('Saved: ${paths.footagePlanFile}');
  }

  /// Feeds the upload form one field at a time and records what went up.
  Future<void> _runHandoffStage(Logger log, {String? videoDir}) async {
    final metadata = _loadExistingMetadata();
    if (metadata.isEmpty) {
      throw PermanentFailure(
        'No metadata for this batch. Run --generate-metadata first.',
      );
    }

    final approvals = ReviewSession.load(paths.approvalsFile);
    final published = YoutubeUploader.load(paths.publishedFile);

    final items = <HandoffItem>[];
    final ordered = metadata.values.toList()
      ..sort((a, b) => a.scriptId.compareTo(b.scriptId));
    for (final entry in ordered) {
      // A video that was rejected in review must not be offered here; the
      // whole point of the review stage is that nothing skips past it.
      final decision = approvals[entry.scriptId];
      if (decision != null && !decision.approved) continue;
      if (published.containsKey(entry.scriptId)) continue;

      final path = _findVideo(entry.scriptId, entry.title, videoDir);
      if (path == null) {
        log.warn('#${entry.scriptId}: file not found, skipping.');
        continue;
      }
      items.add(HandoffItem(
        scriptId: entry.scriptId,
        title: entry.title,
        description: entry.descriptionForUpload,
        tags: entry.hashtags,
        videoPath: path,
      ));
    }

    final done = await HandoffSession(log: log).run(items);
    if (done.isEmpty) {
      log.say('');
      log.say('Nothing recorded.');
      return;
    }

    _markPublishedByHand(done.join(','), log);
  }

  /// Writes a copy-paste sheet for the videos that go up by hand.
  ///
  /// The API covers part of a day's output; the rest is uploaded through the
  /// website, and that means having the title, description and tags somewhere
  /// other than a JSON file.
  void _writeUploadSheet(Logger log, {String? videoDir}) {
    final metadata = _loadExistingMetadata();
    if (metadata.isEmpty) return;

    final published = YoutubeUploader.load(paths.publishedFile);
    final ordered = metadata.values.toList()
      ..sort((a, b) => a.scriptId.compareTo(b.scriptId));

    final sheet = StringBuffer()
      ..writeln('# Upload sheet')
      ..writeln()
      ..writeln('Generated ${DateTime.now().toIso8601String()}')
      ..writeln();

    for (final entry in ordered) {
      final done = published[entry.scriptId];
      final path = _findVideo(entry.scriptId, entry.title, videoDir);

      sheet
        ..writeln('## ${entry.scriptId}. ${entry.title}')
        ..writeln();
      if (done != null) {
        sheet
          ..writeln(done.manual
              ? '_Already uploaded by hand._'
              : '_Already uploaded: ${done.url}_')
          ..writeln();
      }
      sheet
        ..writeln('**File:** ${path ?? 'not found'}')
        ..writeln()
        ..writeln('**Title**')
        ..writeln()
        ..writeln('```')
        ..writeln(entry.title)
        ..writeln('```')
        ..writeln()
        ..writeln('**Description**')
        ..writeln()
        ..writeln('```')
        ..writeln(entry.descriptionForUpload)
        ..writeln('```')
        ..writeln()
        ..writeln('**Tags:** ${entry.hashtags.join(', ')}')
        ..writeln()
        ..writeln('---')
        ..writeln();
    }

    final file = File(p.join(paths.outputDir, 'upload_sheet.md'));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(sheet.toString());
    log.say('Upload sheet: ${file.path}');
  }

  void _writePublished(Map<int, PublishedVideo> videos) {
    YoutubeUploader.save(paths.publishedFile, videos);
  }

  /// Locates a rendered video, allowing for files that were moved out of the
  /// project after rendering.
  String? _findVideo(int scriptId, String title, String? videoDir) {
    final candidates = <String>[
      if (videoDir != null) ...[
        '$videoDir/${ProjectPaths.safeFileName(title)}.mp4',
        '$videoDir/short_$scriptId.mp4',
      ],
      paths.videoFileForScript(scriptId, title: title),
      paths.videoFileForScript(scriptId),
    ];

    for (final path in candidates) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  /// Step between rendering and publishing: a person watches every video.
  Future<void> _runReviewStage(
    Logger log, {
    required bool force,
    String? videoDir,
  }) async {
    final metadata = _loadExistingMetadata();
    if (metadata.isEmpty) {
      throw PermanentFailure(
        'No metadata found. Run --generate-metadata first.',
      );
    }

    // Carried over from the fact check so the reviewer is told what to listen
    // for. Missing scripts.json is not fatal here: the videos still exist and
    // can still be judged, just without the hints.
    final scriptConcerns = {
      for (final script in _loadScriptsForRender())
        if (script.concerns.isNotEmpty) script.id: script.concerns,
    };

    final ffmpeg = await Ffmpeg.resolve();
    final items = <ReviewItem>[];

    for (final entry in metadata.values) {
      final path = _findVideo(entry.scriptId, entry.title, videoDir);
      if (path == null) {
        log.warn('#${entry.scriptId}: no rendered file, skipping review.');
        continue;
      }
      items.add(ReviewItem(
        scriptId: entry.scriptId,
        title: entry.title,
        description: entry.descriptionForUpload,
        videoPath: path,
        seconds: await ffmpeg.probeDuration(path),
        concerns: scriptConcerns[entry.scriptId] ?? const [],
      ));
    }

    if (items.isEmpty) {
      throw PermanentFailure(
        'Nothing rendered to review in '
        '${videoDir ?? paths.finalDir}. If the files were moved, point at '
        'them with --videos <folder>.',
      );
    }
    items.sort((a, b) => a.scriptId.compareTo(b.scriptId));

    final existing =
        force ? <int, Approval>{} : ReviewSession.load(paths.approvalsFile);
    final decisions =
        await ReviewSession(log: log).run(items, existing: existing);

    final ordered = decisions.values.toList()
      ..sort((a, b) => a.scriptId.compareTo(b.scriptId));
    final approved = ordered.where((d) => d.approved).length;

    ReviewSession.save(paths.approvalsFile, decisions);

    log.say('');
    log.say('Approved $approved of ${items.length}:');
    for (final decision in ordered) {
      final mark = decision.approved ? 'ok  ' : 'no  ';
      final title = metadata[decision.scriptId]?.title ?? '';
      final note = decision.note == null ? '' : '  — ${decision.note}';
      log.say('  $mark#${decision.scriptId}  $title$note');
    }
    log.say('');
    log.say('Saved: ${paths.approvalsFile}');
  }

  /// Metadata already written, keyed by script id.
  Map<int, YoutubeMetadata> _loadExistingMetadata() {
    final decoded = readJsonFile(paths.youtubeMetadataFile);
    if (decoded is! Map) return {};

    final list = decoded['videos'];
    if (list is! List) return {};

    final byId = <int, YoutubeMetadata>{};
    for (final node in list.whereType<Map<String, dynamic>>()) {
      final entry = YoutubeMetadata.fromJson(node);
      // A previously flawed entry is worth another attempt.
      if (entry.validate().isEmpty) byId[entry.scriptId] = entry;
    }
    return byId;
  }

  /// Prototype stage: script -> voice -> footage -> MP4.
  ///
  /// Deliberately not part of the default run yet — it has no tests and the
  /// voice is macOS `say`, which is only good enough to prove the pipeline.
  Future<void> _runVideoStage(
    AppConfig config,
    Env env,
    Logger log, {
    String? scriptId,
    String? voiceProvider,
    bool renderAll = false,
    bool force = false,
  }) async {
    final scripts = _loadScriptsForRender();
    if (scripts.isEmpty) {
      throw PermanentFailure(
        'No scripts found. Run the script stage first: '
        'dart run :shorts_factory --generate-scripts',
      );
    }

    final List<Script> queue;
    if (renderAll) {
      final reader = BatchReader(paths: paths);
      final titles =
          reader.metadata().map((id, entry) => MapEntry(id, entry.title));

      final decisions = BatchDecisions.renderQueue(
        scripts: scripts,
        plan: FootagePlan.load(paths.footagePlanFile),
        maxWeakScenes: config.footage.maxWeakScenes,
        force: force,
        existingVideo: (script) =>
            reader.findVideo(script.id, titles[script.id] ?? script.title),
      );

      for (final skipped in decisions.where((d) => !d.render)) {
        log.info('#${skipped.script.id} skipped: ${skipped.reason}');
      }
      queue = decisions.where((d) => d.render).map((d) => d.script).toList();
    } else if (scriptId == null) {
      queue = [scripts.first];
    } else {
      final wanted = int.tryParse(scriptId);
      final match = scripts.where((s) => s.id == wanted);
      if (wanted == null || match.isEmpty) {
        throw PermanentFailure(
          '--script must be one of: ${scripts.map((s) => s.id).join(", ")}',
        );
      }
      queue = [match.first];
    }

    if (queue.isEmpty) {
      log.say('');
      log.say('Everything in this batch is already rendered.');
      return;
    }

    log.say('');
    log.say(queue.length == 1
        ? '  Rendering short #${queue.first.id}: ${queue.first.title}'
        : '  Rendering ${queue.length} shorts');

    final ffmpeg = await Ffmpeg.resolve();
    final tts = createTtsProvider(
      config: voiceProvider == null
          ? config
          : config.copyWith(voiceProvider: voiceProvider),
      env: env,
      ffmpeg: ffmpeg,
      paths: paths,
    );
    await tts.ensureReady();

    log.say('  voice  : ${tts.displayName}'
        '  [${tts.isPaid ? "PAID" : "FREE"}]');
    log.say('  ffmpeg : ${ffmpeg.describe}');

    final pexels = PexelsClient(
      apiKey: env.require(
        'PEXELS_API_KEY',
        hint: 'get a free key at https://www.pexels.com/api/',
      ),
    );

    // A second stock library, searched alongside Pexels. Optional on purpose:
    // one library missing a key must not stop the batch, it just narrows the
    // pool of candidates.
    final pixabayKey = env['PIXABAY_API_KEY'] ?? '';
    final pixabay =
        pixabayKey.isEmpty ? null : PixabayClient(apiKey: pixabayKey);
    if (pixabay == null) {
      log.info('No PIXABAY_API_KEY — searching Pexels only.');
    }

    // Only built when footage selection needs it — rendering otherwise runs
    // with no API key at all.
    LlmProvider? llm;
    LlmClipSelector? selector;
    if (config.footage.llmSelection) {
      llm = createFootageProvider(config, env);
      await llm.ensureReady();
      log.info('Choosing footage with ${llm.displayName}.');
      selector = LlmClipSelector(
        llm: llm,
        log: log,
        maxTokens: 1000,
        shortlistSize: config.footage.shortlistSize,
      );
      log.say('  footage: model-picked from '
          '${config.footage.clipsPerQuery} candidates per query');
    } else {
      log.say('  footage: word-overlap match (no model)');
    }
    log.say('');

    final started = DateTime.now();
    final rendered = <String>[];
    final failed = <int, String>{};

    try {
      final builder = ShortBuilder(
        paths: paths,
        pexels: pexels,
        tts: tts,
        ffmpeg: ffmpeg,
        log: log,
        render: config.render,
        scout: FootageScout(
          pexels: pexels,
          log: log,
          pixabay: pixabay,
          selector: selector,
        ),
      );

      // Titles come from the metadata stage, so a rendered file is named the
      // way it will be published.
      final titles =
          _loadExistingMetadata().map((id, entry) => MapEntry(id, entry.title));

      // Written by --check-footage. Absent means the check was never run, and
      // rendering searches for itself exactly as it always did.
      final footagePlan = FootagePlan.load(paths.footagePlanFile);

      for (var i = 0; i < queue.length; i++) {
        final script = queue[i];
        final plan = footagePlan.forScript(script.id);
        if (queue.length > 1) {
          log.say('');
          log.info('[${i + 1}/${queue.length}] #${script.id} '
              '${script.title}');
        }
        try {
          final built = await builder.build(
            script,
            publishTitle: titles[script.id],
            plan: plan,
          );
          rendered.add(built.path);
        } on PermanentFailure catch (e) {
          // One bad script must not cost the whole batch.
          failed[script.id] = e.message;
          log.error('#${script.id} failed: ${e.message}');
        }
      }

      final elapsed = DateTime.now().difference(started);
      log.say('');
      log.say('Rendered ${rendered.length}/${queue.length} '
          'in ${elapsed.inSeconds}s:');
      for (final path in rendered) {
        log.say('  $path');
      }
      for (final entry in failed.entries) {
        log.say('  #${entry.key} FAILED — ${entry.value}');
      }
      if (selector != null) {
        log.say('  footage choices cost: ${selector.usage}');
      }
      log.say('');
      log.say('Footage: Pexels (free tier — attribution required '
          'when you publish).');
    } finally {
      pexels.close();
      pixabay?.close();
      tts.close();
      llm?.close();
    }
  }

  List<Script> _loadScriptsForRender() {
    final decoded = readJsonFile(paths.scriptsFile);
    if (decoded is! Map) return const [];

    final list = decoded['scripts'];
    if (list is! List) return const [];

    return list.whereType<Map<String, dynamic>>().map(Script.fromJson).toList();
  }

  /// The subject of the batch on disk, as recorded when it was generated.
  ///
  /// The selected ideas are the earliest file that carries it, and every later
  /// stage works on the same batch, so this is the subject in force whatever
  /// the config file says today.
  String? _batchTopic() {
    for (final file in [paths.selectedIdeasFile, paths.scriptsFile]) {
      final decoded = readJsonFile(file);
      if (decoded is! Map) continue;
      final topic = decoded['topic']?.toString();
      if (topic != null && topic.isNotEmpty) return topic;
    }
    return null;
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
    // A script is identified by the idea it came from, and never renumbered.
    //
    // Contiguous ids were the earlier goal, and they cost correctness: a
    // resumed run that adds scripts renumbered the ones already written, so
    // metadata generated against the old numbers described different videos.
    // That is invisible until a finished video carries someone else's title.
    // Gaps in the numbering are the price, and they cost nothing.
    final ordered = scripts.values.toList()
      ..sort((a, b) => a.ideaId.compareTo(b.ideaId));
    final renumbered = [
      for (final script in ordered) script.copyWith(id: script.ideaId),
    ];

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

  // --- Output ---------------------------------------------------------------

  void _printBanner(AppConfig config, LlmProvider llm, Logger log) {
    final costLabel = llm.isPaid ? 'PAID' : 'FREE';
    log.say('');
    log.say('  Shorts Factory');
    log.say('  topic    : ${config.topic}');
    log.say('  language : ${config.language}');
    log.say('  model    : ${llm.displayName}  [$costLabel]');
    log.say('  ideas    : ${config.ideas.numberOfIdeas} -> '
        'best ${config.ideas.numberOfSelectedIdeas}');
    log.say('');
  }

  void _printStatus(AppConfig config, Logger log) {
    final raw = readJsonFile(paths.rawIdeasFile);
    final selected = readJsonFile(paths.selectedIdeasFile);
    final scripts = readJsonFile(paths.scriptsFile);

    log.say('');
    log.say('  Shorts Factory — status');
    log.say('  topic: ${config.topic}');
    log.say('');
    log.say('  [${raw == null ? " " : "x"}] ideas generated'
        '${raw is Map ? "  (${raw["count"]} ideas)" : ""}');
    log.say('  [${selected == null ? " " : "x"}] ideas selected'
        '${selected is Map ? "  (${selected["count"]} ideas)" : ""}');
    final skippedCount =
        scripts is Map ? (scripts['skipped'] as List?)?.length ?? 0 : 0;
    log.say('  [${scripts == null ? " " : "x"}] scripts generated'
        '${scripts is Map ? "  (${scripts["count"]} scripts, "
            "$skippedCount skipped)" : ""}');
    log.say('  [ ] footage downloaded     (not implemented)');
    log.say('  [ ] voice-over generated   (not implemented)');
    log.say('  [ ] videos rendered        (not implemented)');
    log.say('');
  }

  // --- Arguments ------------------------------------------------------------

  static ArgParser _buildParser() {
    return ArgParser()
      ..addFlag('help', abbr: 'h', negatable: false, help: 'Show this help.')
      ..addFlag('verbose', abbr: 'v', negatable: false, help: 'Debug logging.')
      ..addFlag(
        'generate-ideas',
        negatable: false,
        help: 'Run only the idea generation stage.',
      )
      ..addFlag(
        'generate-scripts',
        negatable: false,
        help: 'Run only the script generation stage.',
      )
      ..addFlag(
        'generate-metadata',
        negatable: false,
        help: 'Write YouTube titles, descriptions and hashtags.',
      )
      ..addFlag(
        'retry-footage',
        negatable: false,
        help: 'Search again only for the scripts that could not be '
            'illustrated, leaving the rest of the plan alone.',
      )
      ..addFlag(
        'auto-topic',
        negatable: false,
        help: 'Choose a subject the history has not covered yet, instead of '
            'the one in config.yaml.',
      )
      ..addFlag(
        'long-video',
        negatable: false,
        help: 'Write and render one long horizontal video about the thing '
            'given with --topic.',
      )
      ..addOption(
        'minutes',
        help: 'How long the video should run. Default 6.',
      )
      ..addFlag(
        'check-footage',
        negatable: false,
        help: 'Find footage for every scene before rendering, and drop '
            'scripts that cannot be illustrated.',
      )
      ..addFlag(
        'hand-off',
        negatable: false,
        help: 'Walk through uploading by hand, one field at a time.',
      )
      ..addFlag(
        'upload-sheet',
        negatable: false,
        help: 'Write output/upload_sheet.md for uploading by hand.',
      )
      ..addOption(
        'mark-published',
        help: 'Comma-separated ids you uploaded by hand, so they are not '
            'uploaded again by --publish.',
      )
      ..addFlag(
        'publish',
        negatable: false,
        help: 'Upload approved videos to YouTube.',
      )
      ..addFlag(
        'now',
        negatable: false,
        help: 'With --publish: go live as each upload finishes, instead of '
            'holding them private until the configured slots.',
      )
      ..addOption(
        'max-uploads',
        help: 'With --publish: upload at most this many and exit. Meant for '
            'a scheduled run that repeats.',
      )
      ..addOption(
        'pace',
        help: 'With --publish: minutes to leave between uploads, so a batch '
            'does not go up as a burst.',
      )
      ..addFlag(
        'wait',
        negatable: false,
        help: 'With --publish: when the channel is full, wait for the next '
            'place instead of stopping.',
      )
      ..addOption(
        'privacy',
        allowed: ['private', 'unlisted', 'public'],
        help: 'Privacy of uploaded videos. Unaudited API projects are '
            'forced to private regardless.',
      )
      ..addFlag(
        'youtube-login',
        negatable: false,
        help: 'Authorize this machine to upload to your YouTube channel.',
      )
      ..addFlag(
        'review',
        negatable: false,
        help: 'Watch each rendered video and approve or reject it.',
      )
      ..addOption(
        'videos',
        help: 'Folder holding the rendered files, if they were moved out '
            'of output/final.',
      )
      ..addFlag(
        'make-video',
        negatable: false,
        help: 'Render a finished MP4 from an existing script (prototype).',
      )
      ..addOption(
        'voice',
        allowed: ['elevenlabs', 'kokoro', 'say'],
        help: 'Override voice.provider from config.yaml.',
      )
      ..addOption(
        'script',
        help: 'Which script id to render. Defaults to the first one.',
      )
      ..addFlag(
        'all',
        negatable: false,
        help: 'With --make-video, render every script instead of one.',
      )
      ..addFlag(
        'status',
        negatable: false,
        help: 'Show which stages have already completed.',
      )
      ..addFlag(
        'force',
        negatable: false,
        help: 'Ignore saved results and regenerate from scratch.',
      )
      ..addOption('topic', help: 'Override the topic from config.yaml.')
      ..addOption('count', help: 'Override the number of ideas to generate.')
      ..addOption(
        'provider',
        allowed: ['claude', 'gemini', 'ollama', 'mock'],
        help: 'Override llm.provider from config.yaml.',
      );
  }

  static AppConfig _applyOverrides(AppConfig config, ArgResults args) {
    final rawCount = args.option('count');
    int? count;
    if (rawCount != null) {
      count = int.tryParse(rawCount);
      if (count == null || count < 1) {
        throw ConfigException('--count must be a positive integer.');
      }
    }

    return config.copyWith(
      topic: args.option('topic'),
      numberOfIdeas: count,
      llmProvider: args.option('provider'),
    );
  }

  static String _usage(ArgParser parser) => '''
Shorts Factory — automated YouTube Shorts generator.

Usage:
  dart run                                  Run the pipeline (resumes if possible)
  dart run -- --generate-ideas              Generate and rank ideas only
  dart run -- --generate-scripts            Generate scripts from selected ideas
  dart run -- --status                      Show stage progress
  dart run -- --topic "Amazing space facts" Override the topic
  dart run -- --count 20 --provider mock    Small offline test run

Options:
${parser.usage}

Configuration lives in config/config.yaml; API keys in .env.
''';
}
