#!/usr/bin/env python3
"""Compile the cycling task into one offline HTML file. No network and no microphone."""

import base64
import hashlib
import json
import math
import subprocess
import sys
import tempfile
import wave
from array import array
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / ".build/seed-web.aiff"
TARGET = ROOT / "dist/语音竞速.html"


def packet():
    if not SOURCE.exists():
        raise SystemExit("先执行 ./Scripts/synthesize.sh 生成普通话测试口令")
    with tempfile.TemporaryDirectory(dir=ROOT / ".build") as folder:
        audio = Path(folder) / "voice.wav"
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16", str(SOURCE), str(audio)], check=True)
        with wave.open(str(audio), "rb") as stream:
            if stream.getnchannels() != 1 or stream.getsampwidth() != 2:
                raise ValueError("Expected mono signed 16-bit PCM")
            rate = stream.getframerate()
            pcm = stream.readframes(stream.getnframes())
    levels = array("h", pcm)
    if sys.byteorder != "little":
        levels.byteswap()
    # Same 0.01 peak threshold and 20 ms boundary as LiveCheck.voicedEnd.
    end = max(i + 1 for i, value in enumerate(levels) if abs(value) >= 32768 * 0.01)
    end_ms = math.ceil(50 * end / rate) * 20
    if not 1200 < end_ms < 10000 or not 16000 <= rate <= 48000:
        raise ValueError("Unexpected audio duration or sample rate")
    return {
        "rate": rate,
        "end": end_ms,
        "hash": hashlib.sha256(pcm).hexdigest(),
        "pcm": base64.b64encode(pcm).decode(),
    }


if __name__ == "__main__":
    source = packet()
    template = (ROOT / "Research/voice-trial.html.in").read_text()
    if template.count("__AUDIO__") != 1:
        raise ValueError("Missing audio placeholder")
    TARGET.parent.mkdir(exist_ok=True)
    TARGET.write_text(template.replace("__AUDIO__", json.dumps(source, separators=(",", ":"))))
    print(
        "Offline voice trial", source["rate"], "Hz · voiced end", source["end"], "ms ·", source["hash"]
    )
