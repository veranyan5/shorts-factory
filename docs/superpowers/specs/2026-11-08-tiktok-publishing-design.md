# Publishing to TikTok alongside YouTube

**Status:** approved design, not yet implemented
**Date:** 2026-11-08

## Purpose

`--publish` currently sends approved videos to one place: YouTube, through a
single hardcoded `YoutubeUploader`. The channel this pipeline uploads to was
just switched by hand (re-running the existing `--youtube-login` flow, no
code change needed for that). What the pipeline cannot do yet is reach a
second platform at all — TikTok, where the same Shorts should also land.

TikTok's Content Posting API will only let an unaudited app post publicly
restricted to private/self-only visibility — full public Direct Post needs an
app review that can take weeks and is not guaranteed. The API also offers a
second, narrower capability that sidesteps this entirely: uploading a video to
the authorized creator's own TikTok **inbox as a draft**, which the person
then finishes and posts by hand in the app. That path needs no audit and
matches what was asked for — drafts now, full Direct-Post automation later if
the audit comes through.

## Non-goals

- **Direct public posting to TikTok.** Out of scope until the app is
  audited; nothing here blocks adding it later as a second `TikTokPublisher`
  mode once that happens.
- **Per-video platform selection.** Every approved video goes to every
  configured publisher. No `--platforms` flag.
- **Scheduling TikTok drafts.** A draft is not visible to anyone but the
  uploader until they post it by hand, so `config.schedule` continues to
  apply to YouTube only.
- **Multiple simultaneous YouTube or TikTok accounts.** One token file per
  platform, same as today.

## Architecture

A shared `Publisher` interface, implemented once per platform, so
`_runPublishStage` loops over destinations instead of calling
`YoutubeUploader` by name:

```dart
abstract class Publisher {
  String get id;                    // 'youtube' | 'tiktok'
  String get displayName;
  Future<void> ensureReady();
  Future<bool> isAlreadyPublished(int scriptId);
  Future<PublishOutcome> publish(PublishJob job);
}

class PublishJob {
  final int scriptId;
  final String videoPath;
  final String title;
  final String description;
  final List<String> hashtags;

  /// YouTube: go public at this time (video is uploaded private until then).
  /// TikTok: ignored — a draft has no publish time of its own.
  final DateTime? scheduledAt;

  /// YouTube: private/unlisted/public. TikTok: ignored.
  final String privacy;
}

class PublishOutcome {
  final bool ok;
  final String? remoteId;   // YouTube video id / TikTok publish_id
  final String? message;    // set when ok is false
}
```

`YoutubePublisher` is a thin adapter around the existing `YoutubeAuth` +
`YoutubeUploader` — none of their logic moves. Channel-limit learning,
quota tracking, `published.json`/`upload_history.json` all stay exactly as
they are; the adapter's `publish()` just calls into them and translates the
result into a `PublishOutcome`. `isAlreadyPublished` reads the same history
files it already reads today.

`TikTokPublisher` is new, and genuinely simple by comparison: no privacy
levels, no scheduling, no channel limit. `isAlreadyPublished` checks a new
`output/tiktok_draft_history.json` (permanent, outside `output/metadata/`,
same rationale as `upload_history.json` — survives batch archiving so a
ceiling or a "already sent" fact is not forgotten when the batch is).

## TikTok OAuth

Mirrors `lib/src/publish/youtube_auth.dart`'s shape (a local loopback HTTP
server catches the redirect) with TikTok's actual endpoints and
requirements, confirmed against TikTok's current developer docs:

- Authorize: `https://www.tiktok.com/v2/auth/authorize/`, scope
  `video.upload`, PKCE required for desktop/installed apps
  (`code_challenge`/`code_challenge_method=S256`, with the matching
  `code_verifier` sent on token exchange).
- Token exchange: `POST https://open.tiktokapis.com/v2/oauth/token/`
  (`client_key`, `client_secret`, `code`, `grant_type=authorization_code`,
  `redirect_uri`, `code_verifier`).
- Token lifetimes: access token 2 hours, refresh token 180 days. The
  uploader refreshes automatically before a call if the access token is
  close to expiry; an expired refresh token surfaces as a `PermanentFailure`
  telling the person to run `--tiktok-login` again.

New flag `--tiktok-login`, new token file `.youtube-token.json`-equivalent
at `.tiktok-token.json` (`ProjectPaths.tiktokTokenFile`), new `.env` keys
`TIKTOK_CLIENT_KEY`/`TIKTOK_CLIENT_SECRET`.

## TikTok upload

`POST /v2/post/publish/inbox/video/init/` with `source_info.source =
FILE_UPLOAD`, chunked per TikTok's limits (5–64 MB per chunk, final chunk up
to 128 MB, uploaded sequentially) — every short this pipeline produces is a
few MB, almost always a single chunk. `PULL_FROM_URL` was considered and
rejected: it needs a verified public domain, which this local pipeline has
no reason to stand up. Format is MP4/H.264, exactly what `ClipEncoder` /
`VideoRenderer` already output, so no transcoding step is needed.

## TikTok captions

A separate, short LLM prompt (`lib/src/publish/tiktok_caption_prompts.dart`),
not a reuse of `YoutubeMetadata`: TikTok's caption culture is one short,
punchy line plus trailing hashtags, not a title/long-description split.
Generated lazily — the first time `--publish` needs it for a given script,
not ahead of time during `--generate-metadata` — and cached to
`output/metadata/tiktok_captions.json` keyed by script id, so a second
`--publish` run never re-spends a model call for a video it already has a
caption for.

## Orchestration

Inside `_runPublishStage`, after computing the pending (approved,
not-yet-fully-published) video list the way it does today:

```
publishers = [YoutubePublisher(...), if TikTok configured: TikTokPublisher(...)]

for each pending video (in existing YouTube schedule order):
  job = build PublishJob (title/description/hashtags resolved per publisher
        as needed — TikTok pulls its own caption, not YouTube's)
  for each publisher in publishers:
    if await publisher.isAlreadyPublished(scriptId): continue
    outcome = await publisher.publish(job)
    log outcome; publisher owns recording it to its own history
```

A failure on one platform does not block the other, and a second
`--publish` run is always safe to re-run: each publisher's own history file
is the source of truth for "already handled," independent of the others.

"TikTok configured" means: `TIKTOK_CLIENT_KEY`/`TIKTOK_CLIENT_SECRET` are
present in `.env` **and** `.tiktok-token.json` exists. Missing either is not
an error — `--publish` logs once that TikTok is not set up
(`run --tiktok-login`) and continues YouTube-only, the same way the footage
stage treats a missing `PIXABAY_API_KEY` as "fewer candidates," not a
failure.

## Error handling

Same vocabulary already used throughout the codebase
(`lib/src/core/retry.dart`): network/5xx/429 failures from TikTok's API are
`TransientFailure` and go through the existing `withRetry`; a bad request,
an expired refresh token, or a missing scope is `PermanentFailure` and
surfaces to the log without retrying. A `PermanentFailure` for one video's
TikTok upload does not stop the run — it is logged and the next video (and
YouTube) proceed; that video's TikTok draft is simply retried on the next
`--publish` since it never entered the history file.

## Testing

- `moment`-style pure-logic test for chunk planning: given a file size and
  TikTok's chunk bounds, what chunk plan results (first/last chunk sizes,
  count) — no network, no real file beyond a temp fixture.
- Fake-`http.Client` tests for `TikTokUploader` (init → upload → the
  resulting `publish_id`) and `TikTokAuth` (token exchange and refresh),
  following the same pattern already used in `ollama_provider_test.dart` /
  the existing YouTube auth/uploader tests.
- `TikTokCaptionGenerator` tested against a fake `LlmProvider`, the same way
  `idea_generator_test.dart` / `script_generator_test.dart` already fake it.
- `isAlreadyPublished`/history round-trip tests for `TikTokPublisher`,
  mirroring `footage_plan_test.dart`'s on-disk round-trip style.
- No test talks to a real TikTok endpoint or needs a real token.

## Files touched (new unless noted)

- `lib/src/publish/publisher.dart` — `Publisher`, `PublishJob`,
  `PublishOutcome`.
- `lib/src/publish/youtube_publisher.dart` — adapter around existing
  `YoutubeAuth`/`YoutubeUploader` (unchanged).
- `lib/src/publish/tiktok_auth.dart` — OAuth + PKCE, loopback server.
- `lib/src/publish/tiktok_uploader.dart` — chunked inbox/draft upload.
- `lib/src/publish/tiktok_publisher.dart` — `Publisher` adapter + history.
- `lib/src/publish/tiktok_caption_prompts.dart`,
  `lib/src/publish/tiktok_caption_generator.dart` — caption generation.
- `lib/src/models/tiktok_caption.dart` — `{caption, hashtags}` model.
- `lib/src/core/paths.dart` (modified) — `tiktokTokenFile`,
  `tiktokDraftHistoryFile`, `tiktokCaptionsFile`.
- `lib/src/cli/runner.dart` (modified) — `--tiktok-login` flag/dispatch;
  `_runPublishStage` restructured to loop over `Publisher`s.
- `.env.example` (modified) — `TIKTOK_CLIENT_KEY`/`TIKTOK_CLIENT_SECRET`.
- `README.md` (modified) — short section on TikTok drafts, mirroring the
  existing "When the channel says no" / long-video sections' style.
