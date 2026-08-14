"""Kokoro text-to-speech bridge for the Dart pipeline.

Runs as a long-lived process: loading the model takes several seconds, and a
video has five or six scenes, so paying that once per run rather than once per
scene is the difference between a fast render and a slow one.

Protocol, one JSON object per line each way:

    in   {"text": "...", "out": "/path/scene.wav", "voice": "am_michael"}
    out  {"ok": true, "seconds": 3.21}
         {"ok": false, "error": "..."}

A {"ready": true} line is written once the model is loaded and the process is
accepting work.
"""

import json
import sys

SAMPLE_RATE = 24000


def main() -> None:
    import numpy as np
    import soundfile as sf
    from kokoro import KPipeline

    # 'a' is American English. Kokoro picks the accent from the voice name,
    # but the pipeline still needs the language for phonemisation.
    pipeline = KPipeline(lang_code="a", repo_id="hexgrad/Kokoro-82M")

    print(json.dumps({"ready": True}), flush=True)

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue

        try:
            request = json.loads(line)
            text = request["text"]
            out_path = request["out"]
            voice = request.get("voice", "am_michael")
            speed = float(request.get("speed", 1.0))

            # The pipeline yields one chunk per sentence-ish segment; a scene
            # is a single caption line, so joining them keeps it one file.
            chunks = [
                audio
                for _, _, audio in pipeline(text, voice=voice, speed=speed)
                if audio is not None
            ]
            if not chunks:
                raise RuntimeError("model returned no audio")

            samples = np.concatenate(chunks) if len(chunks) > 1 else chunks[0]
            sf.write(out_path, samples, SAMPLE_RATE)

            print(
                json.dumps({"ok": True, "seconds": len(samples) / SAMPLE_RATE}),
                flush=True,
            )
        except Exception as error:  # noqa: BLE001 - reported to the caller
            print(json.dumps({"ok": False, "error": str(error)}), flush=True)


if __name__ == "__main__":
    main()
