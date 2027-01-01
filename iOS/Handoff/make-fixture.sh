#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
temp=$(mktemp -d .build/speech.XXXXXX)
trap 'rm -rf "$temp"' EXIT
/usr/bin/say -v Tingting --file-format=WAVE --data-format=LEI16@16000 \
    -o "$temp/fixture.wav" '语音测试，现在开始。'
python3 - "$temp" <<'PY'
from pathlib import Path
import sys
import wave

directory = Path(sys.argv[1])
with wave.open(str(directory / "fixture.wav"), "rb") as audio:
    if (audio.getnchannels(), audio.getsampwidth(), audio.getframerate()) != (1, 2, 16000):
        sys.exit("Expected 16 kHz, mono Int16 audio.")
    frames = audio.getnframes()
    pcm = audio.readframes(frames)
if not 0 < frames <= 48000 or len(pcm) != frames * 2 or not any(pcm):
    sys.exit("Speech synthesis failed. Check the installed Tingting voice and run outside the sandbox.")
(directory / "fixture.pcm").write_bytes(pcm)
PY
mv "$temp/fixture.pcm" .build/fixture.pcm
