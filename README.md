# Shorts Factory

Automated YouTube Shorts factory in Dart. Runs locally on macOS.
Give it a topic; it produces finished vertical videos and puts them on your
channel.

---






## Checking footage before rendering

```
dart run :shorts_factory --check-footage
```

Rendering is the expensive step, and it is where an unshowable subject used to
surface — after the fact, in a finished file with black or unrelated scenes.
This stage searches for every scene first and writes `output/state/footage_plan.json`.

A scene counts as weak when nothing was found, or when the model read every
candidate and said none of them illustrates the line. Above
`footage.max_weak_scenes`, the script is skipped by the render stage: some
subjects cannot be shown with stock video at all, and that is far cheaper to
learn from search results than from a rendered file.

The render then uses the plan rather than searching again — so the footage that
was judged is the footage that ships, and the API calls are not paid twice.


## Trying again for what failed

```
dart run :shorts_factory --retry-footage
```

Searches again for the scripts that could not be illustrated, and leaves the
ones that passed alone — re-picking their clips would spend requests to change
videos that were fine.

A failed search is often not a statement about the footage. A library that has
spent its hourly allowance returns nothing for every query, and every scene it
was asked about looks unillustratable. More often the phrasing was wrong: the
scene asked for "steel belts tyre diagram", which exists nowhere, when
"mechanic inspecting tyre" returns thousands. On a retry the failed queries are
rewritten before searching again, and the result is kept only if it is
genuinely better.

## Two stock libraries

Footage is searched on Pexels and Pixabay together, and the candidates are
scored as one pool. A scene only gets a clip that matches what it says if such
a clip exists somewhere, so searching two libraries for the price of one extra
request is the cheapest available improvement to relevance.

Pixabay also returns real keywords per clip. Pexels leaves only a page URL to
guess from, so its candidates are scored on whatever words survived in a slug;
Pixabay's are scored on what the footage actually shows.

`PIXABAY_API_KEY` is free and optional — without it the pipeline runs on
Pexels alone, just with fewer candidates. Either library failing mid-run costs
only its own results, never the other's.

## Fact checking

A finished narration is checked claim by claim before anything is rendered, by
a *different* model from the one that wrote it — a model asked to check its own
work defends it, because the same gap in knowledge that produced the invented
detail makes it look correct on review. Configured under `fact_check:`;
Claude Haiku by default, since judging a claim is a far smaller job than
inventing one.

Each claim comes back as `supported`, `doubtful` or `contradicted`.

A contradicted claim buys exactly one rewrite, with the checker's reason handed
to the writer. Doubt alone does not: plenty of true statements cannot be
confirmed from a model's own knowledge, and rewriting would not make them more
confirmable — it would just churn every script.

Whatever is still unconfirmed is carried into `--review` and printed above the
approve/reject prompt, so the person approving knows what to listen for.

This lowers the rate of invented facts. It does not eliminate them: a check
without sources is still one model's opinion of another's. The review step
remains the thing that actually decides.


## Installing the app

```
./tool/make_installer.sh
```

Builds the release app and wraps it in `dist/ShortsFactory.dmg` — open it and
drag the app onto the Applications folder beside it.

The image is not signed or notarised, which needs an Apple Developer ID.
Without one, Gatekeeper stops the app on any Mac but the one that built it,
and the first launch there has to be a right-click and Open.

It installs the window, not the pipeline. The app drives `dart run`, which
calls ffmpeg, the local speech synthesizer and, for some stages, Ollama. On a
machine without those it opens and cannot run a single stage.

## Not repeating yourself

Every batch records its topic and the titles it selected in
`output/topic_history.json`. The next run passes those titles to the idea
model as things to avoid, so a topic covered last week does not quietly come
back as this week's number three.

The file sits outside `output/metadata/`, which is archived when a new batch
starts — a memory archived along with the batch would not be a memory at all.

Reusing a topic is allowed and only prints a warning: already-published ideas
are excluded either way, but a fresh topic gives the model more room.

## When the channel says no

Two different limits refuse an upload, and they are counted two different
ways.

The **API quota** is 1,600 units per upload out of a daily 10,000, it resets
at midnight Pacific, and uploads made through the website do not spend it.

The **channel's own upload limit** is the one that actually stops a batch. It
is not in Cloud Console, no project setting affects it, it rolls continuously
over 24 hours, it counts everything that reached the channel including hand
uploads, and it is tighter on young channels and on bursts.

The pipeline models both. Before uploading it says how many went up in the
trailing 24 hours and what the channel last allowed; when the channel is
full it says when the next place opens rather than failing into a wall:

```
17 upload(s) in the last 24 hours; the channel last allowed 17.
The channel is full for now. The next place opens at 20:31 (in 2h 27m).
```

The ceiling is learned rather than assumed. Google does not publish the
number and it moves, so being refused is the one moment the real limit is
visible — it is written into `output/upload_history.json` and forgotten again
after a fortnight, since a ceiling learned on a two-week-old channel would
otherwise hold it there forever.

### Leaving it to run unattended

The honest way to walk away is not one long process. A Mac cannot be relied
on to hold one: closing the lid sleeps it whatever assertions are held, and
this machine sleeps after a minute of idle anyway. So instead of a run that
must survive for hours, schedule many short ones that need not:

```bash
tool/schedule_publishing.sh install 60 2 public   # every hour, 2 at a time
tool/schedule_publishing.sh status
tool/schedule_publishing.sh uninstall
```

Privacy is the fourth argument: `private` (the default), `unlisted` or
`public`. Asking for `public` also drops the configured slots, because
YouTube accepts a publish time only on a private video — `status.publishAt`
and `privacyStatus: public` are contradictory, and the API resolves it by
keeping the video private until the slot. Uploading an hour apart already
spreads them, so scheduling on top buys nothing.

Each run uploads at most `--max-uploads` videos and exits. The queue lives on
disk, every upload is recorded the moment it succeeds, and a run with nothing
to do costs a second — so a missed run needs no recovery, and an hour between
runs is the least burst-like way there is to empty a queue.

Two things it cannot do for you.

It does not wake a sleeping Mac. launchd runs a missed job when the machine
next wakes, so an overnight sleep delivers the whole queue at once in the
morning — the burst this exists to avoid. Schedule the wakes as well:

```bash
sudo pmset repeat wakeorpoweron MTWRFSU 09:00:00
```

And macOS withholds Desktop, Documents and Downloads from background jobs, so
a project living in one of them is refused before it starts — silently, as
"Operation not permitted" in a log nobody reads. The install runs the job once
and reads that log, so the answer is a printed instruction rather than an
empty queue in the morning. It schedules a compiled binary partly for this: the
grant is then made to this project's own executable rather than to the whole
Dart SDK.

### Keeping it awake while it runs

A paced run is mostly spent waiting on purpose, so it has to survive being
left alone. While pacing or waiting, the publish stage holds a power
assertion (`caffeinate`) for exactly as long as the queue lasts, released on
exit — including on Ctrl-C or a crash, so the machine is never left awake for
hours by accident.

**Closing the lid still sleeps the Mac.** No assertion beats it, short of
clamshell mode with power and an external display. What is covered is walking
away from an open laptop, which without this would sleep after a minute of
idle and resume only when somebody touched the keyboard.

Being interrupted is safe either way. Each upload is recorded to
`output/metadata/published.json` the moment it succeeds, so a queue that dies
halfway picks up where it stopped and never uploads the same video twice.

Two flags turn waiting into something that does not need watching:

```bash
dart run :shorts_factory --publish --wait --pace 20
```

`--wait` sleeps until the next place opens and carries on. `--pace` leaves a
gap between uploads. The gap matters: seventeen videos went up inside one
hour and the channel refused the eighteenth. Firing a batch as fast as the
network allows is the most burst-like thing this pipeline does, and bursts
are what the limit tightens against.

## Uploading more than the API allows

The YouTube API pays 1,600 quota units per upload out of a daily 10,000, so six
videos a day go up automatically and the rest are uploaded through the website.

For those, run the guided walk-through:

```
dart run :shorts_factory --hand-off
```

It goes video by video: reveals the file in Finder so it can be dragged onto
youtube.com/upload, puts the description on the clipboard, then the tag line,
then records what actually went up. The title needs no step — YouTube reads it
from the file name, and every file is named after its title.

`output/upload_sheet.md` holds the same fields as a plain document, for when
uploading from another machine. After uploading by hand without the
walk-through, record it manually:

```
dart run :shorts_factory --mark-published 7,8,9,10
```

Without that step the next `--publish` run uploads them a second time and the
channel ends up with duplicates. Manual uploads spend no quota, so they never
reduce the automated allowance.

The tally lives in `output/upload_history.json`, outside the batch folder that
gets archived — Google's counter does not reset when a new batch starts, so
neither does this one. It resets at midnight Pacific (11:00 Yerevan in summer,
12:00 in winter), which is when the next six become available.


## The flow

Four commands, one batch of six videos:

```bash
dart run :shorts_factory --youtube-login         #! Login
dart run :shorts_factory --topic "..." --force   # 1. ideas -> scripts -> metadata
dart run :shorts_factory --make-video --all      # 2. render six videos
dart run :shorts_factory --review                # 3. watch each one, approve or reject
dart run :shorts_factory --publish               # 4. approved ones go to the channel
```

**Six per batch is not arbitrary.** The YouTube API charges 1,600 quota units
per upload against a daily allowance of 10,000, so six a day is the ceiling
until Google grants more. Producing ten would just leave four waiting.

**Step 3 is deliberately manual.** The pipeline can write a confidently wrong
claim or pick a clip that misses the line, and neither is detectable without a
person watching. Nothing reaches the channel that you have not seen.

Every step is resumable and writes its result to disk, so an interrupted run
picks up where it stopped rather than starting over — or paying again.

---

## Setup

Dart 3.6+ is the only hard requirement. If you have Flutter, you have it.

```bash
cd shorts_factory
dart pub get
cp .env.example .env      # then paste your keys
```

### FFmpeg — use `ffmpeg-full`, not `ffmpeg`

```bash
brew install ffmpeg-full
```

Homebrew's default `ffmpeg` bottle is built **without libass**, so it has no
`subtitles`, `ass` or `drawtext` filter and cannot draw text into a frame —
captions would ship as a separate track instead of being burned in.
`ffmpeg-full` has libass and installs from a bottle, no compiling. It is
keg-only and never reaches `PATH`; the code finds it anyway, preferring the
capable build and falling back to whatever `PATH` offers.

Whisper is deliberately **not** required — see *Two decisions* below.

### Voice — Kokoro, local and free

```bash
brew install uv espeak-ng
uv venv tool/kokoro-env --python 3.12
VIRTUAL_ENV=tool/kokoro-env uv pip install kokoro soundfile "misaki[en]"
```

Neural, offline, no quota. The model (~350 MB) downloads on first use. Loading
it takes several seconds, so the bridge process starts once per run rather
than once per scene.

macOS ships Python 3.9, which is too old — hence `uv` and its own 3.12.

### YouTube upload

Only needed for step 4.

1. [console.cloud.google.com](https://console.cloud.google.com) → new project
2. APIs & Services → Library → enable **YouTube Data API v3**
3. OAuth consent screen → External → add the scope
   `https://www.googleapis.com/auth/youtube.upload`
4. **Publish the app** (Publishing status → Publish). In *Testing* status
   Google issues refresh tokens that expire after **7 days**, so uploads
   silently stop working every week. Published-but-unverified still shows the
   "Google hasn't verified this app" warning — click through it — but the
   tokens last.
5. Credentials → Create credentials → OAuth client ID → **Desktop app**
6. Paste the two values into `.env`, then:

```bash
dart run :shorts_factory --youtube-login
```

A browser opens, you consent, and the token is stored in
`.youtube-token.json` — gitignored, because it is a standing key to the
channel.

> **Uploads land as private.** An API project that has not passed Google's
> audit has every upload forced to private, whatever the request asks for.
> Open each video in Studio to change that, or apply for the audit.

---

## Commands

```bash
dart run                                       # full run from config.yaml
dart run :shorts_factory --generate-ideas      # ideas only
dart run :shorts_factory --generate-scripts    # scripts only
dart run :shorts_factory --generate-metadata   # titles and descriptions only
dart run :shorts_factory --make-video --all    # render every script
dart run :shorts_factory --make-video --script 3
dart run :shorts_factory --review --videos ~/somewhere   # if files were moved
dart run :shorts_factory --publish --privacy unlisted
dart run :shorts_factory --status              # what has completed so far
dart run :shorts_factory --topic "Amazing space facts"
dart run :shorts_factory --voice say           # free, offline, for iterating
dart run :shorts_factory --help
```

Note the package target: `dart run` alone cannot forward flags.

**Free offline check** — exercises ideas, scripts and rendering with no API
key and no cost:

```bash
dart run :shorts_factory --provider mock --count 20 --force
dart run :shorts_factory --make-video --voice say
```

---

## Two decisions that shape everything

**Scenes are bound to text, not to seconds.** A scene carries the exact
fragment of narration it covers; concatenating every scene reproduces the
script verbatim. The validator enforces it and tests cover it. Without that
invariant nothing downstream can be trusted to line up.

**The voice is synthesized first, and everything is cut against it.** Each
scene's real duration is measured from its own audio file, so footage can
never drift out of sync and caption timings are exact. This is why there is no
speech-recognition stage: we already know what was said and for how long, so
there is nothing to transcribe.

There is deliberately **no fact-checking stage**. A confidently wrong claim
reaches the finished video; that is an accepted trade-off, not an oversight —
and the reason step 3 exists. Scripts are written to disk before any later
stage reads them, so a checker could be inserted without touching either side.

---

## Output

```
output/metadata/ideas_selected.json   best ideas after scoring and dedup
output/metadata/scripts.json          validated scripts + scene plan
output/metadata/youtube.json          titles, descriptions, hashtags
output/metadata/approvals.json        what you approved, and why you rejected
output/metadata/published.json        video ids and links, once uploaded
output/final/<title>.mp4              finished 1080x1920 video
output/drafts/script_N/               per-scene voice, segments, subtitles
output/archive/<date>-<topic>/        previous batches, filed automatically
cache/footage/pexels_<id>.mp4         downloaded clips, reused across runs
logs/run-<timestamp>.log              full log of every run
```

**Videos are named after their title**, because YouTube pre-fills the title
field from the file name — one less thing to copy when uploading by hand.

**Previous batches are archived, never overwritten.** Generating with a new
topic or `--force` moves the last batch — videos, metadata, approvals and
resume checkpoints — into `output/archive/` first.

Each script carries its scene plan:

```json
{
  "id": 1,
  "title": "Living Root Bridges",
  "narration": "This bridge wasn't built. It was grown. ...",
  "estimated_seconds": 24.6,
  "scenes": [
    {
      "index": 0,
      "text": "This bridge wasn't built. It was grown.",
      "description": "roots of a fig tree spanning a river",
      "footage_type": "landscape",
      "search_queries": ["living root bridge meghalaya", "tree roots bridge river"]
    }
  ]
}
```

Ideas whose script failed validation twice appear in a `skipped` array with
the reasons, instead of vanishing silently.

---

## Long horizontal videos

The other half of the channel. One video at a time, horizontal, five or six
minutes, about a single ordinary thing:

```bash
dart run :shorts_factory --long-video --topic "the humble brick" --minutes 6
```

It is its own path, not a mode of the batch pipeline. There is one video, its
subject is given rather than chosen, it is never selected against nine others
and it is never archived when the next batch starts. It lands in `output/long/`
with an `.srt` beside it and an `upload.md` carrying the title, description and
chapter marks.

Three things it does differently from a Short:

**It is planned before it is written.** An outline names five to eight parts,
and each part is written, validated and corrected on its own. Asked for in one
request, a six minute narration comes back shapeless, and the rule that scene
text must reproduce the narration word for word gets fifty chances to fail
instead of five. A part that cannot be written costs one chapter, not the
video.

**Nothing is burned into the picture.** Long videos are watched with sound.
The words ship beside the file as subtitles YouTube can read.

**The length comes from the voice.** How many words six minutes is depends on
who reads them, so the voice is resolved before the first word is written.
Getting this from the config instead is what made the first one 4:19 long.

## Configuration

Everything lives in `config/config.yaml`; keys live in `.env`. Neither is ever
hardcoded in source — including the topic and the audience.

The topic is a fallback. With `one_field_per_video` on — as it is in the
shipped config — each batch is spread across fields instead, one video per
field, and the topic is used only when the flag is off or a subject is given
by hand with `--topic`.

Ten videos on one subject repeat each other however carefully the ideas are
worded, because a subject holds fewer distinct things than a batch holds
videos: ten videos across six named shop fixtures came out as three about
trolleys, two about freezer doors and two about scanners. Handing each video
its own field removes the arithmetic that causes it. The fields are chosen by
rotation, longest-unused first, so the pool is walked through before anything
comes back.

```yaml
topic: "Everyday American foods with origins that sound made up"
language: "English"
# Ad rates follow the viewer's country, not the creator's. This is the one
# lever on RPM the content itself controls: it steers angles, idiom and units.
audience: "viewers in the United States"

ideas:
  number_of_selected_ideas: 6   # matches the YouTube daily upload quota
  one_field_per_video: true     # spread the batch across fields, one each
  weights:                      # must sum to 1.0
    viral: 0.30
    curiosity: 0.30
    shareability: 0.20
    visual: 0.20
  duplicate_threshold: 0.60     # Jaccard similarity above which ideas collide

scripts:
  min_scenes: 3
  max_scenes: 6
  words_per_second: 2.6         # narration pace; lower for Russian (~2.0)
  duration_tolerance: 1.2       # reject if the estimate runs 20%+ over target
  banned_openers: ["hello everyone", "did you know"]

voice:
  provider: "kokoro"            # kokoro | elevenlabs | say
  kokoro_voice: "am_adam"       # 28 voices; a/b = US/UK, f/m = female/male
  kokoro_speed: 1.3             # 1.0 reads slower than the scripts assume

footage:
  llm_selection: true           # the model picks the clip; see below
  clips_per_query: 15
  shortlist_size: 12

render:
  motion: true                  # slow zoom or pan on each scene
  transition_seconds: 0.4       # cross-fade between scenes; 0 = hard cuts
  subtitle_margin: 440          # keeps captions clear of YouTube's own overlay
  subtitle_style: "word"        # one word at a time | "lines" for a 2-line card
  subtitle_font_size: 96        # a single word carries a much bigger size

music:
  enabled: true                 # reads assets/music/*.mp3
  volume: 0.12                  # ducked under the voice automatically
```

**Why the model picks the footage.** Stock APIs answer every query with
thousands of results, so "the search returned something" says nothing about
relevance — the top hit for *hands weaving vines* is a person sewing fabric
indoors. Word overlap against the clip's description narrows the field; the
model then reads the narration and the candidates together and answers what
overlap cannot: does this footage show what the line is about? It may answer
"none of these", in which case the scene renders black rather than misleading.

**Rules the API's JSON Schema subset cannot express** — counts, lengths,
ranges — are enforced in Dart instead. A script that breaks one is regenerated
**once** with the specific problems appended to the prompt; if the retry also
fails, that idea is skipped and the run continues.

---

## Cost

Measured on `claude-opus-5`, one batch of ten:

| Stage | Batch | Per video |
|---|---|---|
| 20 ideas | $0.085 | $0.009 |
| 10 scripts (incl. 7 corrective retries) | $0.414 | $0.041 |
| Footage choices (~55 scenes) | $0.343 | $0.034 |
| Titles and descriptions | $0.081 | $0.008 |
| **Total** | **$0.92** | **$0.092** |

Scripts dominate, and `claude-sonnet-5` writes them for about a third of that
with no visible quality drop. Everything after footage download is local CPU
time: a video renders in 40–70 seconds.

Free tiers and their ceilings:

| Service | Free tier | What it means here |
|---|---|---|
| Kokoro (local) | unlimited | no quota at all |
| Pexels | 200 req/hour | ~11 videos/hour; clips are cached |
| ElevenLabs | 10k chars/month | ~25 videos, then paid |
| YouTube upload | 10k units/day | **6 uploads/day** |

Fully free mode: Kokoro or `--voice say`, `footage.llm_selection: false`, and
`llm.provider: "ollama"`.

---

## Architecture

```
lib/src/
  cli/       argument parsing, stage orchestration, resume
  config/    typed view over config.yaml
  core/      env, logger, retry/backoff, paths, atomic JSON I/O
  llm/       LlmProvider interface + Claude / Ollama / Mock
  models/    data types
  ideas/     prompts, batch generator, scoring & de-duplication
  scripts/   prompts, per-idea generator, validation rules
  voice/     TtsProvider interface + Kokoro / ElevenLabs / say
  footage/   Pexels client, relevance scoring, model-driven selection
  render/    FFmpeg discovery, scene motion, transitions, captions, mux
  publish/   YouTube metadata, review session, OAuth, uploader
tool/        Kokoro bridge (Python), one-off maintenance scripts
```

Design rules the whole thing leans on:

- **Every external service sits behind an interface.** Adding a voice engine
  or a stock library is one new class, not a rewrite — that is how Kokoro was
  added alongside ElevenLabs.
- **Stages exchange JSON files on disk.** That is what makes resume free, and
  what lets you stop after any step.
- **Retries are typed.** `TransientFailure` (429, 5xx, timeouts) backs off and
  retries; `PermanentFailure` (bad key, bad model) stops immediately. A
  `retry-after` hint from the server may only *lengthen* the wait, never
  cancel it — Anthropic answers an overloaded 529 with `retry-after: 0`, and
  honouring that literally would hammer a server that just said it is full.
- **Nothing destructive is silent.** A new batch archives the old one; an
  outage never replaces good metadata with an empty file.

### Talking to Claude

There is no official Anthropic SDK for Dart, so `ClaudeProvider` calls the
Messages API over raw HTTP. Two details worth knowing:

- It uses **structured outputs** (`output_config.format` with a JSON Schema),
  so replies are guaranteed to parse. The schema subset is restricted: no
  `minItems`/`maxItems`, and every object needs `additionalProperties: false`
  plus a full `required` list — which is why count and length checks live in
  Dart.
- A safety refusal returns **HTTP 200** with `stop_reason: "refusal"`, not an
  error status. The provider checks `stop_reason` before reading content.

---

## Tests

```bash
dart analyze     # must report "No issues found!"
dart test        # 129 tests, no network
```

Everything testable without a network is tested: scoring, de-duplication,
script validation, caption timing, clip relevance, review decisions, retry
backoff, file naming, quota arithmetic. Stages that talk to real services are
exercised against fake providers.
