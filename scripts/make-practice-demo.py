#!/usr/bin/env python3
"""Generate the app's short, original vocal-tone practice sample.

Both the melody and the three short lyric lines are original SingYourWayUp
material created for the welcome demo. They are synthesised here from
harmonic sine tones; no third-party recordings, lyrics or annotations are used.
"""

import math
import struct
import wave
from pathlib import Path


SAMPLE_RATE = 16_000
# (start_ms, original lyric, [(midi note, duration_ms), ...]) - one syllable per note.
PHRASES = [
    (450, "慢慢唱", [(60, 430), (62, 430), (64, 700)]),
    (2_760, "轻声唱稳", [(64, 420), (67, 400), (65, 400), (64, 680)]),
    (5_360, "收住尾巴", [(62, 420), (64, 460), (62, 400), (60, 860)]),
]


def syllable(note, duration):
    frequency = 440 * 2 ** ((note - 69) / 12)
    length = SAMPLE_RATE * duration // 1000
    harmonics = []
    for n in range(1, 10):
        overtone = frequency * n
        vowel = math.exp(-((overtone - 780) / 310) ** 2)
        harmonics.append((n, (0.65 + vowel) / n))
    normalizer = sum(amplitude for _, amplitude in harmonics)
    for i in range(length):
        t = i / SAMPLE_RATE
        envelope = min(1, t / 0.062, (length - i) / SAMPLE_RATE / 0.105)
        phase = 2 * math.pi * frequency * t + 0.08 * math.sin(2 * math.pi * 5.0 * t)
        value = sum(amplitude * math.sin(n * phase) for n, amplitude in harmonics)
        yield int(10_500 * envelope * value / normalizer)


def timestamp(milliseconds):
    seconds, remainder = divmod(milliseconds, 1000)
    minutes, seconds = divmod(seconds, 60)
    return f"00:{minutes:02d}:{seconds:02d},{remainder:03d}"


def main():
    destination = Path(__file__).resolve().parents[1] / "Resources" / "PracticeDemo"
    destination.mkdir(parents=True, exist_ok=True)
    audio = [0] * (SAMPLE_RATE * 8)
    cues = []
    for index, (start, lyric, notes) in enumerate(PHRASES, 1):
        cursor = start
        for note, duration in notes:
            first = cursor * SAMPLE_RATE // 1000
            samples = list(syllable(note, duration))
            audio[first:first + len(samples)] = samples
            cursor += duration + 70
        cues.append(f"{index}\n{timestamp(start)} --> {timestamp(cursor - 70)}\n{lyric}")
    with wave.open(str(destination / "Demo.wav"), "wb") as file:
        file.setparams((1, 2, SAMPLE_RATE, 0, "NONE", "not compressed"))
        file.writeframes(struct.pack(f"<{len(audio)}h", *audio))
    (destination / "Demo.srt").write_text("\n\n".join(cues) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
