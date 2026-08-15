# Desktop app — review and publish

**Status:** approved design, not yet implemented
**Date:** 2026-08-15

## Purpose

Reviewing a batch is the one step of this pipeline a person cannot delegate,
and it is the step with the worst tooling: the terminal prints a path, a video
opens in another window, and the decision is a keystroke back in the terminal.
Everything else — generating, rendering, uploading — already runs unattended.

This app makes reviewing a single-window job: the video plays beside its
title, description, tags and unverified claims, and the decision is one key
away. It then uploads what was approved.

## Non-goals

Deliberately absent from this version:

- **Generating anything.** Ideas, scripts, metadata and rendering stay in the
  CLI. Each would need its own progress and cancellation handling, and none of
  them benefits from a window the way reviewing does.
- **Settings.** Configuration stays in `config/config.yaml`.
- **Manual-upload assistance.** Uploading currently goes through the API only.
  `--hand-off` remains in the CLI if it is needed again.
- **Re-rendering a rejected video.** A rejection is a note to regenerate, and
  regeneration is a CLI job.

Each of these is addable later. None of them is needed to prove the app is
better than the terminal at the thing it replaces.

## Architecture

A separate Flutter package in this repository:

```
app/                  Flutter desktop app
  pubspec.yaml        depends on shorts_factory by path
lib/                  the existing core package, unchanged in its dependencies
```

The core `pubspec.yaml` keeps its current dependencies (args, http, path,
yaml, test, lints). Flutter and `media_kit` live in `app/pubspec.yaml` only, so
`dart test` still runs the core's suite without a Flutter toolchain.

The alternative — turning the root package into a Flutter app — was rejected:
it would put Flutter into the core's dependencies, move the core's tests onto
`flutter test`, and leave the CLI as an awkward appendage.

A local HTTP server between app and core was also considered and deferred. It
is the right shape for a future phone client, and moving to it later is cheap
because the core is already a separate package with no terminal dependency.

## State

The app has no store of its own. It reads and writes the same files the CLI
does:

| File | Carries |
|---|---|
| `output/metadata/youtube.json` | title, description, tags |
| `output/state/scripts.json` | narration, scenes, fact-check concerns |
| `output/metadata/approvals.json` | approve/reject decisions |
| `output/metadata/published.json` | what went up in this batch |
| `output/upload_history.json` | every upload, for the daily quota |
| `output/final/*.mp4` | the videos |

This is what lets the two front ends be mixed freely: generate in the terminal,
approve in the app, upload from either.

### `BatchReader` (new, in the core)

Assembling that picture currently happens inside `runner.dart`, in private
methods (`_loadExistingMetadata`, `_loadScriptsForRender`, the title-to-file
lookup). If the app reimplemented it, the two copies would drift apart at the
first format change and no test would notice.

So the core gains a `BatchReader` that returns the batch as a list of
`BatchVideo`:

- `scriptId`, `title`, `description`, `tags`
- `narration`, `concerns` (from the fact check)
- `videoPath`, `seconds`
- `approval` (approved / rejected / undecided)
- `published` (video id and URL, or absent)

`runner.dart` moves onto the same reader, so this removes duplication rather
than adding it. This is the only change the app requires in the core.

Writing goes through code that already exists: approvals in the format
`ReviewSession` writes, uploads through `YoutubeUploader` with its existing
history and its quota window anchored to midnight Pacific. The app invents no
rule of its own.

### Refreshing

On demand: a refresh button, plus a re-read when the window regains focus. No
filesystem watching — a batch changes once a day, and a watcher would be
machinery serving nothing.

Thumbnails are the first frame, extracted once per video with ffmpeg into a
cache directory.

## Screens

One window, list on the left, work on the right. Navigation between screens is
mostly absent by design: the task is uniform, and paging through it is faster
than steering.

**Left — the batch.** Every rendered video with its thumbnail, title, duration
and state: undecided, approved, rejected, published. Videos carrying
fact-check concerns show a badge with the count, so where the traps are is
visible before opening anything.

**Right — one of three states.**

*Reviewing.* The video plays inline. Beside it: the title, description and tags
exactly as they will reach YouTube, the full narration, and the unverified
claims in a block of their own — placed where they cannot be missed rather
than in small print. Buttons for approve, reject and skip, with the `A`, `R`,
`S` keys doing the same, because that is what the hands already know and it is
faster than the mouse.

*Publishing.* Shown when approved videos are waiting. The queue, an upload
button, per-video progress, and links to the results.

*Empty.* No batch: the commands that would produce one.

**Top — a status strip:** the batch topic, approved out of total, uploads made
today.

## Long operations

Uploading is network work, not computation, so no isolates: the event loop
handles it as long as nothing synchronous blocks it.

The app drives its own queue, one video at a time, updating state after each.
This mirrors the CLI, and for the same reason — every successful upload is
written to the log immediately, so stopping between videos is safe.

Cancellation therefore stops the queue *after* the current video rather than
aborting it. An aborted upload would spend quota for nothing, and an unwritten
log entry becomes a duplicate on the next run.

## Errors

Failures are already typed in the core, and the app leans on that. Transient
ones retry with backoff, silently. Permanent ones surface with the same plain
reading the CLI gives: a missing channel is not reported as a token problem,
and a spent quota is called what it is. One failed upload does not stop the
queue.

`Logger` output is captured into a panel in the window. Without it, the first
puzzling error sends the user back to the terminal, which is the whole thing
this app exists to avoid.

## Testing

Two layers.

`BatchReader` gets ordinary core tests against fixture files, alongside the
existing suite.

The app gets widget tests over the review flow with a fake reader and a fake
uploader: that an approval is recorded, that a rejected video never enters the
upload queue, that fact-check concerns are on screen before the decision is
taken. `flutter test` runs separately and does not disturb `dart test`.

Keeping the UI thin is a condition, not a preference. If logic spreads into
widgets, the core's tests stop guaranteeing behaviour, and widget tests are a
poor substitute for that coverage.

## Risks

**`media_kit` is a third-party dependency** carrying native playback libraries.
It is confined to the app package, but it is the one place where the project
takes on something it does not control. If it proves troublesome, falling back
to opening the system player costs little — the rest of the design does not
depend on inline playback.

**Two front ends over one set of files** can race if both run at once. In
practice they will not: the CLI generates, the app reviews. Worth remembering
rather than defending against for now.
