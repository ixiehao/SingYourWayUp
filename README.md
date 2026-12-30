# Sing Your Way Up

![Sing Your Way Up: learn a song, one line at a time — with a framed screenshot of the practice screen](website/assets/share-en.png)

**Practice one line at a time.** A free, open-source Mac app for learning songs line by line: bring your own audio and lyrics, align them on your Mac, then loop, slow down and transpose any line until you can sing it — in any language.

[Website](https://ixiehao.github.io/SingYourWayUp/) · [Download the release](https://github.com/ixiehao/SingYourWayUp/releases/latest) · [简体中文](#简体中文)

![The practice window: a Japanese song aligned line by line, kana above the lyrics, romanization below, and the selected line's time range beside a Sing This Line button](website/assets/practice.webp)

*Line 1 of 12 in 春の小川 — kana above the lyric, romanization below, the line's exact time range, and a button that plays only that line.*

## What it does

- **One line, on repeat.** Play or loop just the selected line, with a gap long enough to sing it back. Step through the song with ⌘↑ and ⌘↓, slow down to 0.5×, and transpose down up to four semitones into a key you can reach.
- **Automatic alignment on your Mac.** Whisper recognises the sung words locally; an optional Spleeter vocal model separates the voice when the mix is crowded. About 190 MB and 39 MB, downloaded in the app only if you want them.
- **Calibration you can correct.** Every boundary is drawn on the waveform with its confidence. Drag, split or merge, preview the result, then apply it or keep the timing you had. If the vocal model is missing or fails, the app falls back to the original mix on its own.
- **Readings for foreign lyrics.** Kana above Japanese lyrics, romanization under Japanese and Korean lines, Jyutping for Cantonese. [More below](#learning-a-song-in-another-language).
- **Pitch feedback, if you want it.** The microphone icon opens a pitch panel that tells you whether a line sits above or below the note. It only listens after you turn it on.
- **Honest difficulty labels.** Every song is automatically labelled Rookie, Ace or Vocal Star — estimated only from the lyric pace at original speed, line length, pauses between lines, and how much the lyrics repeat.
- **Pass tracking, off by default.** Turn on *Line pass tracking* in Settings → Practice to mark lines you have passed, add a Pass button (⌘↩), a progress count, and a jump to the next line still waiting.
- **Private by default.** Songs, timings and practice progress stay in a local library on your Mac. Lyric search is the only network call: it goes to LRCLIB, and only when you ask for it. The app ships no music and has no account or telemetry.
- **Four interface languages.** English, 简体中文, 日本語 and 한국어. The Chinese interface is named 歌王练成记.

## Learning a song in another language

Learning a song in another language is simpler than it looks. Even if you don't know kana yet, you can still learn to sing a Japanese song. Import the original lyrics and let the app find where each line sits. Then practise the same line three ways: read the kana or Jyutping, follow the romanization, and sing it back over the loop — at a speed you choose, in a key you can reach.

- **Japanese:** kana readings above the lyric, romanization below. Tap a word or a line in the pronunciation panel to hear the macOS voice read it.
- **Korean:** romanization under each line, with a word-by-word pronunciation panel.
- **Cantonese:** Jyutping with tone numbers under the lyric, plus a Cantonese pronunciation panel.
- **Any language:** slow it down, transpose it, and loop just the line that keeps slipping. Lines you have passed are marked, so the ones still waiting stay visible.

![The calibration view: a waveform with the selected line's boundaries, its exact time range, and a Boundary Tools menu](website/assets/calibrate.webp)

*Line-by-line calibration: waveform, exact time range, and a preview you can accept or discard.*

**Reading the lyrics first?** [Yomigoyomi](https://ixiehao.github.io/Yomigoyomi/) is a Japanese learning app from the same developer: kana readings above the Japanese text, read-aloud on your Mac, sentence-by-sentence shadowing, and words saved with the sentences you met them in.

## How it works

1. **Bring your own song.** Add an audio file with the lyrics you already have: LRC with timings, or plain TXT, SRT, VTT and Markdown. Timed lyrics start out ready to practise.
2. **Align it on your Mac.** Automatic alignment runs locally. Lines it is unsure about are marked *To Review* and can be fixed on the waveform.
3. **Sing one line at a time.** Play or loop the line, leave a gap to sing back, slow down and transpose, then pass the line and move to the next one.

Supported audio: MP3, FLAC, M4A, AAC, WAV, AIFF and CAF, plus WMA and APE when the optional media helper is present. An NCM helper is not bundled; local builds can opt in with `SINGYOURWAYUP_BUNDLE_NCM_HELPER=1`. Audio and lyrics must be yours to use; Sing Your Way Up does not download music.

## Install

The latest release is **0.1.49**. Download the DMG from [Releases](https://github.com/ixiehao/SingYourWayUp/releases/latest) and drag the app into Applications.

- **Requirements:** an Apple Silicon Mac (arm64) and macOS 14 Sonoma or later.
- **First launch:** the app is Developer ID signed and notarized by Apple. Open the DMG, drag **Sing Your Way Up** into Applications, and open it normally.
- **Models:** nobody has to install anything to try the built-in practice demo. For automatic alignment, open **Settings → Local Components** and install the core components, the Whisper model and, optionally, the vocal separation model.

<img src="website/assets/settings.webp" width="380" alt="The Settings window: interface language, follow-the-lyrics and romanization options, the Line pass tracking switch, installed local components and the current version">

*Settings: line pass tracking, local component status, and the version and build number.*

**Verification.** The 0.1.49 release was installed in isolation and launched with an isolated data directory on macOS 27.3. The app is signed with a Developer ID (`codesign --verify --deep --strict` passes), carries Hardened Runtime and the audio-input entitlement, and the DMG is notarized and stapled (`xcrun stapler validate` passes). The test Mac accepted the bundle in `spctl --assess` with Gatekeeper disabled. The bundle reports 0.1.49 (61) as arm64 with only the optional FFmpeg helper embedded. The v0.1.49 source tag had 366 Swift tests in its reported baseline, with 37 skipped and 0 failures. The newer source tree, including unreleased cache and packaging fixes, has 385 Swift tests total, 37 skipped and 0 failures. All 8 packaging regression tests also passed. Upgrading from earlier builds keeps reading the existing library. See [name and upgrade compatibility](docs/naming.md).

## Build from source

Requires macOS and the Xcode Swift toolchain:

```sh
./scripts/build-app.sh
open .build/SingYourWayUp.app
```

To run the tests:

```sh
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
mkdir -p "$SWIFTPM_MODULECACHE_OVERRIDE"
swift test --disable-sandbox --manifest-cache local
python3 scripts/test-package-dmg.py
python3 -B scripts/check-localizations.py
python3 -B scripts/test-check-localizations.py
python3 -B scripts/test-maintenance-check.py
```

Optional helpers: `./scripts/build-whisper.sh` builds the local alignment program, `./scripts/prepare-media-helper.sh` prepares the WMA/APE helper. `./scripts/prepare-ncm-helper.sh` prepares an NCM helper for personal local builds; it is bundled only when `SINGYOURWAYUP_BUNDLE_NCM_HELPER=1` is set.

## Documentation

[Maintenance notes](docs/README.md) · [Offline review tool](docs/maintenance-check.md) · [Alignment engine and experiments](docs/alignment.md) · [Japanese song sources](docs/japanese-song-sources.md) · [Korean song sources](docs/korean-song-sources.md) · [Local lyrics benchmark](docs/local-lyrics-benchmark.md) · [Website](docs/WEBSITE.md) · [Releasing](docs/RELEASING.md) · [Third-party notices](NOTICE) · [MIT License](LICENSE)

## 简体中文

**歌王练成记**（英文、日文和韩文界面名为 Sing Your Way Up）是一款免费开源的 Mac 逐句练唱应用：导入自己的音频和歌词，在本机自动对齐，再逐句循环、放慢、换调，直到能把这一句唱下来。

即便你不会日语五十音，也能轻松学唱日语歌。

- 逐句播放与循环、留空档跟唱、0.5× 慢速、降调；日语假名、日语和韩语罗马字、粤语粤拼辅助；每首歌自动标注跟唱难度（小白/达人/歌王）；可选的麦克风音准面板；「学习过关」默认关闭，可在「设置 → 练唱」开启。
- 自动校准用 Whisper 在本机识别演唱，可选 Spleeter 人声分离模型（约 190 MB 与 39 MB，需要时在应用内下载）；人声模型缺失、损坏或分离失败时，自动改用原曲完成逐句复核。
- 歌曲、时间码和练习进度保存在本机曲库；只在主动搜索歌词时向 LRCLIB 发送查询。软件不提供音乐下载。
- 正式发布版 0.1.49 适用于 Apple Silicon、macOS 14 或更高版本，使用 Developer ID 签名，并已通过 Apple 公证。v0.1.49 的Swift 测试基线共 366 项，跳过 37 项，失败 0 项；包含未发布修复的源码 Swift 测试共 385 项，跳过 37 项，失败 0 项，另有 8 项打包回归测试通过。

**想把歌词先读懂？** 同作者的日语学习应用 [Yomigoyomi（日语每日一读）](https://ixiehao.github.io/Yomigoyomi/zh-hans/) 为日语原文加假名注音，可听本机朗读、逐句跟读；遇到生词还能连同原句一起收藏复习。

[中文官网](https://ixiehao.github.io/SingYourWayUp/zh/) · [完整使用指南](docs/guide.zh-CN.md) · [从旧版升级](docs/naming.md) · [第三方许可](NOTICE)
