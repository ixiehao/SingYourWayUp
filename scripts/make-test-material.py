#!/usr/bin/env python3
"""Create private test audio from original lines using installed macOS voices."""
import json
import math
import subprocess as sp
import sys
import wave
from array import array
from pathlib import Path

LANGUAGES = {
    "zh": ("Tingting", ["星光落在回家的小河", "你的歌声越过山坡", "我把明天轻轻唱和",
                       "风吹开安静的窗", "远方还留着一束光", "今晚我们一起歌唱"]),
    "ja": ("Kyoko", ["夜の風が町を通る", "窓辺の星が光る", "明日も君と歌おう",
                    "海の向こうに月が出る", "遠い鐘の音が聞こえる", "この道を歩いて帰ろう"]),
    "en": ("Samantha", ["A silver lantern lights the shore", "We hear the distant ocean roar", "I sing until the stars are gone",
                        "The winter wind is soft tonight", "My window holds a candlelight", "Come home before the morning light"]),
    "ko": ("Yuna", ["하늘 위에 작은 별이 빛나요", "바람을 따라 노래 불러요", "내일도 우리 함께 걸어요",
                    "조용한 밤에 불빛이 보여요", "멀리서 파도 소리가 들려요", "오늘도 함께 노래해요"]),
}
RATE = 16000


def run(args):
    sp.run(args, check=True, stdout=sp.DEVNULL)


def voice(text, language, out, index):
    name = LANGUAGES[language][0]
    stem = out / f"voice-{index}"
    run(["say", "-v", name, "-r", "139", "-o", str(stem.with_suffix(".aiff")), text])
    run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(stem.with_suffix(".aiff")),
         "-af", "silenceremove=start_periods=1:start_duration=0.025:start_threshold=-42dB,areverse,"
                "silenceremove=start_periods=1:start_duration=0.025:start_threshold=-42dB,areverse",
         "-ac", "1", "-ar", str(RATE), str(stem.with_suffix(".wav"))])
    with wave.open(str(stem.with_suffix(".wav"))) as file:
        pcm = array("h", file.readframes(file.getnframes()))
    if len(pcm) < RATE / 5:
        raise RuntimeError(f"No speech generated for {language}: {name}")
    return pcm


def timestamp(seconds, dotted=False):
    milliseconds = round(seconds * 1000)
    minute, rest = divmod(milliseconds, 60000)
    second, ms = divmod(rest, 1000)
    if dotted:
        return f"{minute:02}:{second:02}.{ms:03}"
    return f"00:{minute:02}:{second:02},{ms:03}"


def build(name, lyrics, out, ordinal, bed):
    out.mkdir(parents=True, exist_ok=True)
    labels = []
    audio = array("h", [0]) * int(1.10 * RATE)
    for index, (lang, text) in enumerate(lyrics):
        pcm = voice(text, lang, out, ordinal * 10 + index)
        start = len(audio) / RATE
        audio.extend(pcm)
        labels.append({"text": text, "language": lang, "start": start, "end": len(audio) / RATE})
        audio.extend(array("h", [0]) * int((4.0 if index == 1 else 1.1) * RATE))
    if bed:
        for index, sample in enumerate(audio):
            time = index / RATE
            chord = (130.8128, 146.8324, 110.0, 98.0)[int(time / 2) % 4]
            amplitude = 360 * (0.55 + 0.45 * math.cos(math.pi * time) ** 2)
            backing = amplitude * (math.sin(2 * math.pi * chord * time) + 0.40 * math.sin(2 * math.pi * chord * 1.5 * time))
            audio[index] = max(-32768, min(32767, round(0.88 * sample + backing)))
    with wave.open(str(out / f"{name}.wav"), "wb") as file:
        file.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
        file.writeframes(audio.tobytes())
    run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(out / f"{name}.wav"),
         "-ar", "44100", "-b:a", "128k", str(out / f"{name}.mp3")])
    (out / f"{name}.json").write_text(json.dumps(labels, ensure_ascii=False, indent=2), encoding="utf-8")
    plain = "\n".join(line["text"] for line in labels) + "\n"
    (out / f"{name}.txt").write_text(plain, encoding="utf-8")
    (out / f"{name}.md").write_text(f"---\ntitle: {name}\n---\n# {name}\n\n[Chorus]\n" +
                                     "\n".join(f"**{line['text']}**" for line in labels) + "\n", encoding="utf-8")
    (out / f"{name}.lrc").write_text("".join(f"[{timestamp(line['start'], True)}]{line['text']}\n"
                                            for line in labels), encoding="utf-8")
    srt = "".join(f"{i}\n{timestamp(line['start'])} --> {timestamp(line['end'])}\n{line['text']}\n\n"
                  for i, line in enumerate(labels, 1))
    (out / f"{name}.srt").write_text(srt, encoding="utf-8")
    (out / f"{name}.vtt").write_text("WEBVTT\n\n" + srt.replace(",", "."), encoding="utf-8")


def main():
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(".build/lab/fixtures")
    cases = []
    for language, (_, lines) in LANGUAGES.items():
        cases.extend([(f"{language}-1", [(language, line) for line in lines[:3]], False),
                      (f"{language}-2", [(language, line) for line in lines[3:]] + [(language, lines[3])], True)])
    for language in ("zh", "ja", "ko"):
        cases.append((f"{language}-en", [(language, LANGUAGES[language][1][0]), ("en", LANGUAGES["en"][1][0]),
                                        (language, LANGUAGES[language][1][1]), ("en", LANGUAGES["en"][1][1])], True))
    for ordinal, (name, lines, bed) in enumerate(cases):
        build(name, lines, out, ordinal, bed)
        print(name, flush=True)


if __name__ == "__main__":
    main()
