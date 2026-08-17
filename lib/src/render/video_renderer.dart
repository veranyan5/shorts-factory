import 'dart:io';

import '../core/logger.dart';
import '../core/retry.dart';
import '../voice/tts_provider.dart';
import 'ffmpeg.dart';

/// One scene ready to be rendered: its voice track and the clip to show.
class RenderScene {
  RenderScene({
    required this.index,
    required this.voice,
    required this.clipPath,
    this.clipStartSeconds = 0,
    this.isStill = false,
  });

  final int index;
  final VoiceClip voice;

  /// Downloaded stock footage. Null renders a black frame instead, so one
  /// failed search does not lose the whole video.
  final String? clipPath;

  /// Where to start inside the clip, skipping any fade-in from black. Taken
  /// from position zero, such a fade opens the scene on darkness and reads as
  /// a video that failed to render.
  final double clipStartSeconds;

  /// The footage is a photograph. It is fed to ffmpeg as a single frame held
  /// for the scene's length, and the camera move is what keeps it from
  /// reading as a stalled video.
  final bool isStill;
}

/// Assembles scenes into a finished vertical MP4 with FFmpeg.
///
/// Every scene is rendered to its own segment first, then concatenated. That
/// costs one extra pass but keeps each FFmpeg invocation simple enough to
/// debug, and lets a single bad clip fail loudly instead of corrupting a
/// 200-argument filter graph.
class VideoRenderer {
  VideoRenderer({
    required this.workDir,
    required this.log,
    required this.ffmpeg,
    this.width = 1080,
    this.height = 1920,
    this.fps = 30,
    this.motion = true,
    this.transitionSeconds = 0.4,
    this.musicPath,
    this.musicVolume = 0.12,
    this.subtitleMarginV = 440,
    this.subtitleStyle = 'word',
    this.subtitleFontSize = 96,
  });

  final String workDir;
  final Logger log;
  final Ffmpeg ffmpeg;
  final int width;
  final int height;
  final int fps;

  /// Slow zoom or pan on every scene. Stock clips are often near-static, and
  /// a still frame under a talking voice reads as a slideshow.
  final bool motion;

  /// Cross-fade between scenes. 0 gives hard cuts.
  final double transitionSeconds;

  /// Optional bed under the narration. Null renders voice only.
  final String? musicPath;

  /// Bed level before ducking, as a fraction of its own loudness.
  final double musicVolume;

  /// How far a scene zooms over its length.
  static const _zoomRange = 0.15;

  /// Captions must not swallow the picture: two lines is what fits above the
  /// UI chrome on a phone without covering the subject.
  static const maxSubtitleLines = 2;
  static const maxSubtitleChars = 26;

  /// `word` puts one word on screen at a time, which is what holds attention
  /// in a feed. `lines` shows a two-line card with the spoken words filling
  /// in as they are said. `none` leaves the picture alone and writes the
  /// subtitles beside the video instead, which is what a long horizontal
  /// video wants: it is watched with sound, and YouTube can be given the file
  /// so the words are searchable and switchable.
  final String subtitleStyle;

  bool get _burnsNothing => subtitleStyle == 'none';

  /// Pixels, in the real 1080x1920 frame — see [_buildAss]. A single word
  /// carries a much larger size than a two-line card can.
  final int subtitleFontSize;

  /// Distance from the bottom of the frame, in real pixels.
  ///
  /// YouTube draws the video title, channel name and description snippet over
  /// the lower part of a Short, so captions sitting just above the frame edge
  /// end up underneath that chrome. This clears it.
  final int subtitleMarginV;

  Future<String> render({
    required List<RenderScene> scenes,
    required String outputPath,
  }) async {
    if (scenes.isEmpty) {
      throw PermanentFailure('Nothing to render: no scenes.');
    }

    Directory(workDir).createSync(recursive: true);

    final crossfade = scenes.length > 1 ? transitionSeconds : 0.0;

    final segments = <String>[];
    for (var i = 0; i < scenes.length; i++) {
      final scene = scenes[i];
      final segment = '$workDir/segment_${scene.index}.mp4';
      // Every scene but the last carries an extra tail for the cross-fade.
      await _renderSegment(
        scene,
        segment,
        extraSeconds: i == scenes.length - 1 ? 0 : crossfade,
      );
      segments.add(segment);
      log.debug('Scene ${scene.index}: '
          '${scene.voice.seconds.toStringAsFixed(1)}s segment ready');
    }

    final videoTrack = '$workDir/video.mp4';
    if (crossfade > 0) {
      await _concatWithTransitions(segments, scenes, crossfade, videoTrack);
    } else {
      await _concat(segments, videoTrack);
    }

    final audioTrack = '$workDir/voice.m4a';
    await _concat(scenes.map((s) => s.voice.path).toList(), audioTrack);

    // ASS when it will be burned in (exact control), SRT when it ships as a
    // separate file (universally supported, and what YouTube accepts).
    final burnable = ffmpeg.canBurnSubtitles && !_burnsNothing;
    final subtitles =
        burnable ? '$workDir/subtitles.ass' : '$workDir/subtitles.srt';
    File(subtitles).writeAsStringSync(
      burnable ? _buildAss(scenes) : _buildSrt(scenes),
    );

    await _mux(
      video: videoTrack,
      audio: audioTrack,
      subtitles: subtitles,
      outputPath: outputPath,
    );

    // Written beside the finished video rather than left in the work
    // directory, which is where the caller would have to go looking for it.
    if (_burnsNothing) {
      final beside = outputPath.replaceAll(RegExp(r'\.mp4$'), '.srt');
      File(subtitles).copySync(beside);
      log.info('Subtitles written to $beside — upload it with the video.');
    }

    return outputPath;
  }

  /// Scales the clip to cover the frame, crops the overflow, and trims it to
  /// the length of the narration for this scene. Short clips are looped so a
  /// 6-second stock shot can carry a 9-second line.
  ///
  /// [extraSeconds] pads the tail so the next scene has something to
  /// cross-fade into without the visible content getting shorter.
  Future<void> _renderSegment(
    RenderScene scene,
    String outputPath, {
    double extraSeconds = 0,
  }) async {
    final duration = scene.voice.seconds + extraSeconds;
    final clip = scene.clipPath;

    final args = <String>[
      '-y',
      if (clip != null && scene.isStill) ...[
        // A photograph has no duration of its own: -loop holds the one frame
        // and -t below decides how long the scene lasts.
        '-loop', '1',
        '-i', clip,
      ] else if (clip != null) ...[
        '-stream_loop', '-1',
        // Before -i so ffmpeg seeks the input rather than decoding and
        // discarding, which also keeps the skipped part out of every loop.
        if (scene.clipStartSeconds > 0)
          ...['-ss', scene.clipStartSeconds.toStringAsFixed(3)],
        '-i', clip,
      ] else ...[
        '-f', 'lavfi',
        '-i', 'color=c=black:s=${width}x$height:r=$fps',
      ],
      '-t', duration.toStringAsFixed(3),
      '-an',
      '-vf', _sceneFilter(
        scene.index,
        duration,
        hasClip: clip != null,
        // Motion matters most on a still: without it the scene is a frozen
        // photograph, which reads as the video having stopped.
        isStill: scene.isStill,
      ),
      '-c:v', 'libx264',
      '-preset', 'veryfast',
      '-crf', '23',
      outputPath,
    ];

    await ffmpeg.run(args, 'segment ${scene.index}');
  }

  /// Frames the clip and, when [motion] is on, drifts the camera across it.
  ///
  /// The clip is first cropped to a frame larger than the output so the zoom
  /// has room to work; without that headroom, zooming would upscale the
  /// footage and soften it.
  String _sceneFilter(
    int index,
    double duration, {
    required bool hasClip,
    bool isStill = false,
  }) {
    final fit = 'scale=$width:$height:force_original_aspect_ratio=increase,'
        'crop=$width:$height,fps=$fps';

    // A still with no movement is indistinguishable from a stalled player,
    // so the camera move is applied to photographs whatever the setting says.
    if ((!motion && !isStill) || !hasClip) return '$fit,format=yuv420p';

    final zoomed = (1 + _zoomRange);
    final overscanW = (width * zoomed).round();
    final overscanH = (height * zoomed).round();
    final frames = (duration * fps).round().clamp(1, 1 << 30);

    // Vary the move per scene so a six-scene video does not repeat one
    // gesture six times.
    final String zoom;
    final String x;
    const centeredY = "ih/2-(ih/zoom/2)";
    switch (index % 4) {
      case 0: // push in
        zoom = "min(1+${(_zoomRange / frames).toStringAsFixed(6)}*in,$zoomed)";
        x = "iw/2-(iw/zoom/2)";
      case 1: // pull out
        zoom = "max($zoomed-${(_zoomRange / frames).toStringAsFixed(6)}*in,1)";
        x = "iw/2-(iw/zoom/2)";
      case 2: // drift right
        zoom = "$zoomed";
        x = "(iw-iw/zoom)*in/$frames";
      default: // drift left
        zoom = "$zoomed";
        x = "(iw-iw/zoom)*(1-in/$frames)";
    }

    return 'scale=$overscanW:$overscanH:force_original_aspect_ratio=increase,'
        'crop=$overscanW:$overscanH,fps=$fps,'
        "zoompan=z='$zoom':x='$x':y='$centeredY':d=1:s=${width}x$height:"
        'fps=$fps,format=yuv420p';
  }

  /// Concat demuxer — no re-encode, so this is fast and lossless.
  Future<void> _concat(List<String> inputs, String outputPath) async {
    final listFile = File('$outputPath.txt');
    listFile.writeAsStringSync(
      inputs.map((path) => "file '${File(path).absolute.path}'").join('\n'),
    );

    await ffmpeg.run([
      '-y',
      '-f', 'concat',
      '-safe', '0',
      '-i', listFile.path,
      // Voice segments arrive as WAV or MP3 depending on the TTS backend and
      // must be re-encoded; video segments already share a codec, so copy.
      if (outputPath.endsWith('.mp4')) ...['-c', 'copy'] else ...[
        '-c:a', 'aac',
        '-b:a', '160k',
      ],
      outputPath,
    ], 'concat ${inputs.length} file(s)');
  }

  /// Mixes the bed under the voice.
  ///
  /// `sidechaincompress` pushes the music down whenever the narrator speaks
  /// and lets it back up in the gaps, which is what keeps a bed from fighting
  /// the voice. `loudnorm` then brings the whole mix to the loudness social
  /// platforms normalise to, so the video is not quieter than everything
  /// around it in the feed.
  String _audioGraph() => '[2:a]aloop=loop=-1:size=2147483647,'
      'volume=$musicVolume,afade=t=in:st=0:d=1.5[bed];'
      '[bed][1:a]sidechaincompress=threshold=0.03:ratio=8:'
      'attack=5:release=300[ducked];'
      '[ducked][1:a]amix=inputs=2:duration=shortest:normalize=0[mixed];'
      '[mixed]loudnorm=I=-14:TP=-1.5:LRA=11[a]';

  /// Cross-fades the segments together.
  ///
  /// Each transition consumes [seconds] of overlap, so a plain concat would
  /// leave the video shorter than the narration. Segments were padded by
  /// exactly that much when rendered, and every fade starts at the point the
  /// scene's own audio ends — so the finished video still runs for the sum of
  /// the voice durations, and picture stays aligned with speech.
  Future<void> _concatWithTransitions(
    List<String> segments,
    List<RenderScene> scenes,
    double seconds,
    String outputPath,
  ) async {
    final filters = <String>[];
    var offset = 0.0;
    var previous = '0:v';

    for (var i = 1; i < segments.length; i++) {
      offset += scenes[i - 1].voice.seconds;
      final label = i == segments.length - 1 ? 'out' : 'v$i';
      filters.add('[$previous][$i:v]xfade=transition=fade:'
          'duration=${seconds.toStringAsFixed(3)}:'
          'offset=${offset.toStringAsFixed(3)}[$label]');
      previous = label;
    }

    await ffmpeg.run([
      '-y',
      for (final segment in segments) ...['-i', segment],
      '-filter_complex', filters.join(';'),
      '-map', '[out]',
      '-c:v', 'libx264',
      '-preset', 'veryfast',
      '-crf', '23',
      outputPath,
    ], 'cross-fade ${segments.length} scenes');
  }

  Future<void> _mux({
    required String video,
    required String audio,
    required String subtitles,
    required String outputPath,
  }) async {
    File(outputPath).parent.createSync(recursive: true);

    final music = musicPath;

    if (_burnsNothing) {
      // Nothing over the picture and no subtitle track: the words ship as a
      // file of their own. Muxing them in as well would put a second copy in
      // front of anyone whose player turns subtitles on by default.
      await ffmpeg.run([
        '-y',
        '-i', video,
        '-i', audio,
        if (music != null) ...['-i', music],
        if (music != null) ...[
          '-filter_complex', _audioGraph(),
          '-map', '0:v',
          '-map', '[a]',
        ],
        '-c:v', 'copy',
        '-c:a', 'aac',
        '-b:a', '160k',
        '-shortest',
        outputPath,
      ], 'final mux (no subtitles in the picture)');
      return;
    }

    if (ffmpeg.canBurnSubtitles) {
      // Styling lives in the ASS file itself, so no force_style is needed.
      await ffmpeg.run([
        '-y',
        '-i', video,
        '-i', audio,
        if (music != null) ...['-i', music],
        '-vf', 'subtitles=filename=$subtitles',
        if (music != null) ...[
          '-filter_complex', _audioGraph(),
          '-map', '0:v',
          '-map', '[a]',
        ],
        '-c:v', 'libx264',
        '-preset', 'medium',
        '-crf', '21',
        '-c:a', 'aac',
        '-b:a', '160k',
        '-shortest',
        outputPath,
      ], 'final mux (burned-in subtitles)');
      return;
    }

    log.warn('This ffmpeg has no libass — subtitles go in as a separate '
        'track instead of burned into the picture. '
        'Burned-in captions need an ffmpeg built with libass.');

    await ffmpeg.run([
      '-y',
      '-i', video,
      '-i', audio,
      '-i', subtitles,
      '-map', '0:v',
      '-map', '1:a',
      '-map', '2:s',
      '-c:v', 'copy',
      '-c:a', 'aac',
      '-b:a', '160k',
      '-c:s', 'mov_text',
      '-shortest',
      outputPath,
    ], 'final mux (soft subtitles)');
  }


  /// Subtitles come straight from the scene text — no speech recognition
  /// needed, because we already know exactly what was spoken and for how long.
  ///
  /// A scene's line is split into cues of at most [maxSubtitleLines] lines so
  /// captions never cover the picture. Each cue gets the share of the scene's
  /// duration matching its share of the words, which tracks the voice closely
  /// enough at these lengths without per-word alignment.
  String _buildSrt(List<RenderScene> scenes) {
    final buffer = StringBuffer();
    var cueNumber = 1;

    for (final cue in _buildCues(scenes)) {
      buffer
        ..writeln('${cueNumber++}')
        ..writeln('${_timestamp(cue.start)} --> ${_timestamp(cue.end)}')
        ..writeln(cue.text)
        ..writeln();
    }
    return buffer.toString();
  }

  /// Splits every scene into subtitle cards built from timed words.
  ///
  /// Word timings come from the voice backend when it reports them and are
  /// estimated from word length otherwise, so captions line up with speech
  /// either way.
  List<_Cue> _buildCues(List<RenderScene> scenes) {
    final cues = <_Cue>[];
    var sceneStart = 0.0;

    for (final scene in scenes) {
      final words = scene.voice.wordTimings
          .map((w) => WordTiming(
                text: w.text,
                start: sceneStart + w.start,
                end: sceneStart + w.end,
              ))
          .toList();
      sceneStart += scene.voice.seconds;
      if (words.isEmpty) continue;

      var lines = <List<WordTiming>>[];
      var line = <WordTiming>[];
      var lineLength = 0;

      void closeLine() {
        if (line.isEmpty) return;
        lines.add(line);
        line = <WordTiming>[];
        lineLength = 0;
      }

      void closeCue() {
        closeLine();
        if (lines.isEmpty) return;
        cues.add(_Cue(lines: lines));
        lines = <List<WordTiming>>[];
      }

      for (final word in words) {
        final needed = line.isEmpty ? word.text.length : lineLength + 1 + word.text.length;
        if (needed > maxSubtitleChars) {
          closeLine();
          if (lines.length == maxSubtitleLines) closeCue();
        }
        line.add(word);
        lineLength = line.fold<int>(-1, (sum, w) => sum + w.text.length + 1);
      }
      closeCue();
    }
    return cues;
  }


  /// The same cues as [_buildSrt], written as ASS.
  ///
  /// ASS is used for the burned-in path because it carries its own canvas
  /// size and supports karaoke timing. Handed an SRT, libass lays text out on
  /// a small default canvas and scales the result up, so the font ends up far
  /// larger than the number suggests and it re-wraps our lines. With
  /// `PlayResX/Y` pinned to the real frame the font size is in actual pixels,
  /// and `WrapStyle: 2` disables re-wrapping.
  String _buildAss(List<RenderScene> scenes) {
    final buffer = StringBuffer()
      ..writeln('[Script Info]')
      ..writeln('ScriptType: v4.00+')
      ..writeln('PlayResX: $width')
      ..writeln('PlayResY: $height')
      // 2 = break only where we put a break.
      ..writeln('WrapStyle: 2')
      ..writeln('ScaledBorderAndShadow: yes')
      ..writeln()
      ..writeln('[V4+ Styles]')
      ..writeln('Format: Name, Fontname, Fontsize, PrimaryColour, '
          'SecondaryColour, OutlineColour, BackColour, Bold, Italic, '
          'Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, '
          'BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, '
          'MarginV, Encoding')
      // BorderStyle 1 outlines each glyph; a filled box would be BorderStyle 3.
      // PrimaryColour is the spoken colour, SecondaryColour the upcoming one:
      // words start white and fill to amber as they are said.
      // One word at a time needs no second colour: nothing is "upcoming"
      // within a card, so PrimaryColour does all the work.
      ..writeln('Style: Default,Helvetica,$subtitleFontSize,'
          '${_isWordStyle ? "&H00FFFFFF" : "&H0000D7FF"},&H00FFFFFF,'
          '&H00000000,&H00000000,'
          '-1,0,0,0,100,100,0,0,1,${_isWordStyle ? 5 : 3},0,2,'
          '60,60,$subtitleMarginV,1')
      ..writeln()
      ..writeln('[Events]')
      ..writeln('Format: Layer, Start, End, Style, Name, MarginL, MarginR, '
          'MarginV, Effect, Text');

    if (_isWordStyle) {
      for (final word in _wordCues(scenes)) {
        buffer.writeln('Dialogue: 0,${_assTimestamp(word.start)},'
            '${_assTimestamp(word.end)},Default,,0,0,0,,'
            '${word.text.toUpperCase()}');
      }
    } else {
      for (final cue in _buildCues(scenes)) {
        buffer.writeln('Dialogue: 0,${_assTimestamp(cue.start)},'
            '${_assTimestamp(cue.end)},Default,,0,0,0,,${_karaoke(cue)}');
      }
    }
    return buffer.toString();
  }

  bool get _isWordStyle => subtitleStyle == 'word';

  /// One caption per spoken word, laid end to end.
  ///
  /// Each word is held until the next one starts rather than only for its own
  /// measured length: the small silences between words would otherwise blink
  /// the caption off and back on several times a second.
  List<WordTiming> _wordCues(List<RenderScene> scenes) {
    final words = <WordTiming>[];
    var sceneStart = 0.0;

    for (final scene in scenes) {
      final timings = scene.voice.wordTimings;
      for (var i = 0; i < timings.length; i++) {
        final word = timings[i];
        final isLast = i == timings.length - 1;
        final end = isLast ? scene.voice.seconds : timings[i + 1].start;
        words.add(WordTiming(
          text: word.text,
          start: sceneStart + word.start,
          end: sceneStart + end,
        ));
      }
      sceneStart += scene.voice.seconds;
    }
    return words;
  }

  /// Builds the karaoke run for a cue.
  ///
  /// `\kf` fills each word over its own duration, so the caption lights up in
  /// time with the voice instead of appearing all at once.
  static String _karaoke(_Cue cue) {
    final buffer = StringBuffer();

    for (var l = 0; l < cue.lines.length; l++) {
      if (l > 0) buffer.write(r'\N');
      final line = cue.lines[l];
      for (var w = 0; w < line.length; w++) {
        final word = line[w];
        final centiseconds = (word.seconds * 100).round().clamp(1, 60000);
        buffer.write('{\\kf$centiseconds}${word.text}');
        if (w < line.length - 1) buffer.write(' ');
      }
    }
    return buffer.toString();
  }

  /// ASS wants H:MM:SS.cc — one digit of hours, centiseconds.
  static String _assTimestamp(double seconds) {
    final total = Duration(milliseconds: (seconds * 1000).round());
    final h = total.inHours;
    final m = (total.inMinutes % 60).toString().padLeft(2, '0');
    final s = (total.inSeconds % 60).toString().padLeft(2, '0');
    final cs = ((total.inMilliseconds % 1000) ~/ 10).toString().padLeft(2, '0');
    return '$h:$m:$s.$cs';
  }

  static String _timestamp(double seconds) {
    final total = Duration(milliseconds: (seconds * 1000).round());
    final h = total.inHours.toString().padLeft(2, '0');
    final m = (total.inMinutes % 60).toString().padLeft(2, '0');
    final s = (total.inSeconds % 60).toString().padLeft(2, '0');
    final ms = (total.inMilliseconds % 1000).toString().padLeft(3, '0');
    return '$h:$m:$s,$ms';
  }


}

/// One subtitle card: up to two lines, with the words that make it up so the
/// active word can be highlighted as it is spoken.
class _Cue {
  _Cue({required this.lines});

  /// Each line is a run of timed words. Line breaks live between runs.
  final List<List<WordTiming>> lines;

  Iterable<WordTiming> get words => lines.expand((line) => line);

  double get start => words.first.start;
  double get end => words.last.end;

  String get text => lines.map((l) => l.map((w) => w.text).join(' ')).join('\n');
}
