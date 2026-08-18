import 'package:flutter/foundation.dart';
import 'package:shorts_factory/shorts_factory.dart';

/// Where an upload got to, for one video.
enum UploadState { waiting, uploading, done, failed }

/// Everything the window shows, and every action it can take.
///
/// Deliberately thin: it reads through [BatchReader] and writes through the
/// core's own writers, so the rules — what counts as pending, how approvals
/// are stored, how the quota is counted — stay in the package that has tests
/// for them. Nothing here re-decides any of that.
class BatchStore extends ChangeNotifier {
  BatchStore({required this.projectRoot, required this.log})
      : paths = ProjectPaths(projectRoot);

  final String projectRoot;
  final ProjectPaths paths;
  final Logger log;

  List<BatchVideo> videos = const [];
  String topic = '';
  int? selectedId;

  /// Per-script upload state, shown while a queue runs.
  final Map<int, UploadState> uploads = {};
  final Map<int, String> uploadErrors = {};

  bool isPublishing = false;
  bool _cancelRequested = false;

  BatchVideo? get selected {
    final id = selectedId;
    if (id == null) return null;
    for (final video in videos) {
      if (video.scriptId == id) return video;
    }
    return null;
  }

  List<BatchVideo> get pendingUpload =>
      videos.where((v) => v.isPendingUpload).toList();

  int get approvedCount => videos.where((v) => v.isApproved).length;
  int get undecidedCount =>
      videos.where((v) => v.approval == null && v.isRendered).length;

  /// Uploads made since the quota last reset, counted by the core so the app
  /// and the CLI never disagree about how many are left.
  int get uploadedToday => YoutubeUploader.uploadedToday(
        YoutubeUploader.loadHistory(paths.uploadHistoryFile),
      );

  void refresh() {
    final reader = BatchReader(paths: paths);
    videos = reader.read();
    topic = reader.topic;

    // Keep the selection if it survived the reload; otherwise fall to the
    // first video still waiting for a decision, which is where the work is.
    if (selected == null) {
      selectedId = videos
          .firstWhere(
            (v) => v.approval == null && v.isRendered,
            orElse: () => videos.isEmpty
                ? BatchVideo(
                    scriptId: -1,
                    title: '',
                    description: '',
                    tags: const [],
                    narration: '',
                    concerns: const [],
                    videoPath: null,
                    approval: null,
                    published: null,
                  )
                : videos.first,
          )
          .scriptId;
      if (selectedId == -1) selectedId = null;
    }
    notifyListeners();
  }

  void select(int scriptId) {
    selectedId = scriptId;
    notifyListeners();
  }

  /// Records a decision and moves to the next undecided video.
  void decide(int scriptId, {required bool approved}) {
    final decisions = ReviewSession.load(paths.approvalsFile);
    decisions[scriptId] = Approval(
      scriptId: scriptId,
      approved: approved,
      decidedAt: DateTime.now(),
    );
    ReviewSession.save(paths.approvalsFile, decisions);
    log.info('#$scriptId ${approved ? "approved" : "rejected"}');

    final next = _nextUndecidedAfter(scriptId);
    refresh();
    if (next != null) selectedId = next;
    notifyListeners();
  }

  void skip() {
    final current = selectedId;
    if (current == null) return;
    final next = _nextUndecidedAfter(current);
    if (next != null) {
      selectedId = next;
      notifyListeners();
    }
  }

  int? _nextUndecidedAfter(int scriptId) {
    final ordered = videos.where((v) => v.isRendered).toList();
    final at = ordered.indexWhere((v) => v.scriptId == scriptId);
    for (var i = at + 1; i < ordered.length; i++) {
      if (ordered[i].approval == null) return ordered[i].scriptId;
    }
    return null;
  }

  void cancelPublishing() {
    if (!isPublishing) return;
    _cancelRequested = true;
    log.warn('Stopping after the current upload.');
    notifyListeners();
  }

  /// Uploads every approved video that is not up yet.
  ///
  /// One at a time, saving after each: that is what makes stopping between
  /// videos safe. Cancelling therefore ends the queue after the current
  /// upload rather than aborting it — an aborted upload spends quota for
  /// nothing and can leave the log unwritten, which becomes a duplicate on
  /// the next run.
  /// When the channel will take another upload, or null while it has room.
  ///
  /// Read by the panel so the window is visible before the button is pressed
  /// rather than discovered by being refused.
  DateTime? get channelFreesAt => YoutubeUploader.nextFreeSlot(
        YoutubeUploader.loadHistory(paths.uploadHistoryFile),
        limit: channelLimit,
      );

  /// How many uploads sit inside the channel's rolling 24 hour window.
  int get uploadsInWindow => YoutubeUploader.uploadsInLastDay(
        YoutubeUploader.loadHistory(paths.uploadHistoryFile),
      ).length;

  /// The ceiling the channel last allowed.
  int get channelLimit =>
      YoutubeUploader.observedChannelLimit(paths.uploadHistoryFile);

  /// Set while the queue is paused waiting for the channel, so the window can
  /// say what it is doing instead of looking hung.
  DateTime? waitingUntil;

  Future<void> publishApproved({
    required String privacy,
    List<DateTime> slots = const [],
    Duration? pace,
    bool waitForSlot = false,
  }) async {
    if (isPublishing) return;

    final queue = pendingUpload;
    if (queue.isEmpty) {
      log.info('Nothing approved is waiting to go up.');
      return;
    }

    final env = Env.load('$projectRoot/.env');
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

    // The queue now spends most of its time waiting on purpose, and this
    // machine sleeps after a minute of idle.
    final awake = (pace != null || waitForSlot)
        ? await KeepAwake.hold(log, because: 'while the queue runs')
        : null;

    isPublishing = true;
    _cancelRequested = false;
    uploads
      ..clear()
      ..addEntries(queue.map((v) => MapEntry(v.scriptId, UploadState.waiting)));
    uploadErrors.clear();
    notifyListeners();

    final published = YoutubeUploader.load(paths.publishedFile);
    final metadata = BatchReader(paths: paths).metadata();

    try {
      var index = -1;
      for (final video in queue) {
        index++;
        if (_cancelRequested) {
          log.warn('Stopped. ${published.length} uploaded.');
          break;
        }

        uploads[video.scriptId] = UploadState.uploading;
        notifyListeners();

        try {
          final result = await withRetry(
            () => uploader.upload(
              metadata: metadata[video.scriptId]!,
              videoPath: video.videoPath!,
              publishAt: index < slots.length ? slots[index] : null,
            ),
            maxAttempts: 3,
            log: log,
            label: 'upload of #${video.scriptId}',
          );

          published[result.scriptId] = result;
          YoutubeUploader.save(paths.publishedFile, published);
          YoutubeUploader.appendHistory(paths.uploadHistoryFile, result);

          uploads[video.scriptId] = UploadState.done;
          log.info('#${video.scriptId} -> ${result.url}');
        } on PermanentFailure catch (e) {
          uploads[video.scriptId] = UploadState.failed;
          uploadErrors[video.scriptId] = e.message;
          log.error('#${video.scriptId} failed: ${e.message}');

          // A channel refusal is the exception to the rule below. Every
          // remaining video would be refused the same way, and marking
          // twenty of them failed in a row says the batch is broken when
          // what happened is that the channel is full for a few hours.
          if (YoutubeUploader.isChannelLimit(e.message)) {
            YoutubeUploader.recordLimitRefusal(paths.uploadHistoryFile);
            uploads[video.scriptId] = UploadState.waiting;

            final free = channelFreesAt;
            if (free == null || !waitForSlot) {
              log.warn(free == null
                  ? 'The channel is full for now.'
                  : 'The channel is full until ${_clock(free.toLocal())}. '
                      'The rest are still waiting.');
              notifyListeners();
              break;
            }

            log.warn('The channel is full until ${_clock(free.toLocal())} — '
                'waiting. Stop is still available.');
            if (!await _waitUntil(free)) break;

            index--; // This one never went up.
            continue;
          }

          // Anything else: one failure must not stop the queue, since the
          // rest may be perfectly uploadable and finding out costs nothing.
        }
        notifyListeners();

        // Paced on purpose: the channel limit tightens on bursts, and a
        // queue uploaded as fast as the network allows is the most burst-
        // like thing this app does.
        if (pace != null && video != queue.last && !_cancelRequested) {
          log.info('Pausing ${pace.inMinutes} minute(s) before the next one.');
          if (!await _waitUntil(DateTime.now().add(pace))) break;
        }
      }
    } finally {
      awake?.release();
      uploader.close();
      auth.close();
      isPublishing = false;
      waitingUntil = null;
      refresh();
    }
  }

  /// Sleeps until [moment], in short steps so Stop still answers promptly.
  ///
  /// Returns false when the wait was cancelled, so the caller stops rather
  /// than carrying on as though it had waited.
  Future<bool> _waitUntil(DateTime moment) async {
    waitingUntil = moment;
    notifyListeners();

    while (DateTime.now().isBefore(moment)) {
      if (_cancelRequested) {
        waitingUntil = null;
        notifyListeners();
        return false;
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }

    waitingUntil = null;
    notifyListeners();
    return true;
  }

  static String _clock(DateTime local) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(local.hour)}:${two(local.minute)}';
  }
}
