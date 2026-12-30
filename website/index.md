# Sing Your Way Up — Learn any song, one line at a time.

> A free Mac app for learning songs line by line: bring your own audio and lyrics, align them on your Mac, then loop, slow down and transpose any line until you can sing it.

<https://ixiehao.github.io/SingYourWayUp/>

Sing Your Way Up (歌王练成记) is a free, MIT-licensed macOS app for learning songs line by line. Recognition, alignment and playback all run locally: no account, no uploads, no bundled music.

## How it works

1. **Bring your own song** — an audio file plus the lyrics you already have: LRC with time codes, or plain TXT, Markdown, SRT and VTT. Timed lyrics are ready to practise immediately.
2. **Align it on your Mac** — automatic alignment listens locally with Whisper, optionally separating the vocal first, and records how sure it is about every line boundary. Where the mix is dense, you fix it by hand.
3. **Sing one line at a time** — play or loop a single line, slow it down, leave a gap to sing back, transpose into a key you can reach, then pass the line and move on.

## Features

- **One line, on repeat**: loop the selected line with a pause long enough to sing it back; step through the song with ⌘↑ and ⌘↓.
- **Automatic alignment, on device**: Whisper recognises the sung words locally (about 190 MB); an optional Spleeter vocal model separates the voice when the mix is crowded (about 39 MB). Both download in the app only if you want them.
- **Readings for foreign lyrics**: kana above Japanese lines, romanization under Japanese and Korean lines, Jyutping with tones for Cantonese.
- **Keys that fit your voice**: transpose a line down until it sits in your range; the app shows the line's span in semitones and how far it has been lowered.
- **Calibration you can correct**: every boundary is drawn on the waveform — drag, split or merge, read the confidence, preview and apply or keep the original timing.
- **Your library stays on your Mac**: songs, timings and practice progress live in a local library. Lyric search is the only network call; it goes to LRCLIB and only when you ask.

## Import

- Audio: MP3, FLAC and M4A/AAC play directly; WAV, AIFF and CAF open as-is; WMA and APE need an optional import component; NCM import is not bundled.
- Lyrics: LRC with time codes is ready at once; TXT, Markdown, SRT and VTT are aligned on-device with the local Whisper model; dual-language LRC shows the translation under each line.
- Text decoding covers UTF-8, GB18030, Shift JIS and EUC-KR.

## Practice

- Shortcuts: ⌘O add songs, ⇧⌘O open lyrics, Space play/pause, ⌘↩ pass this line, ⌘↑/⌘↓ previous/next line, ⌘L loop this line, ⌘E edit lyrics, ⇧⌘E recalibrate this line, ⌥⌘Z undo merge.
- Every song gets an automatic difficulty label — Rookie, Ace or Vocal Star — estimated only from lyric pace at original speed, line length, pauses between lines and lyric repetition.

## Install and requirements

- An Apple Silicon Mac (arm64) with macOS 14 Sonoma or later.
- Your own audio files and lyrics; the app ships no music.
- Release 0.1.49 is Developer ID signed and notarized by Apple. Drag the app into Applications to install it.
- Release v0.1.49: 366 Swift tests total, 37 skipped, 0 failed; newer source tree with unreleased fixes: 383 Swift tests total, 37 skipped, 0 failed.
- Local components (readings dictionary, Whisper small-q5_1 about 190 MB, Spleeter 2stems about 39 MB, MIT) are installed from Settings → Local Components.

## Download and source

- [Download the latest release](https://github.com/ixiehao/SingYourWayUp/releases/latest)
- [Source code](https://github.com/ixiehao/SingYourWayUp) — MIT licence; third-party components and model licences are listed in NOTICE.
- [Yomigoyomi](https://ixiehao.github.io/Yomigoyomi/): a Japanese learning app from the same developer.

## Other languages

- [简体中文](https://ixiehao.github.io/SingYourWayUp/zh/index.md)
- [日本語](https://ixiehao.github.io/SingYourWayUp/ja/index.md)
- [한국어](https://ixiehao.github.io/SingYourWayUp/ko/index.md)
