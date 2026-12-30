#!/usr/bin/env python3
"""Regenerate the four 1200 x 630 share cards in website/assets/share-*.png.

    python3 scripts/make-social-cards.py

Layout comes from scripts/social_card_template.py, the same unified template
used by the other products (brand row, 51px two-line headline, description,
footer, framed screenshot on the right). Only the palette and the copy below
are product specific.

Palette: the purple app icon is kept as is, so the card is tuned to it — a
deep-purple ground derived from the icon (#1C0E3E -> #4B1A96) with the icon's
mint highlight (#5FE3C0) as the headline accent and the label colour #D8CDEF
for supporting text.
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from social_card_template import render  # noqa: E402

REPO = Path(__file__).resolve().parent.parent
ASSETS = REPO / "website" / "assets"

PRODUCT = {
    "name": "Sing Your Way Up",
    "icon": ASSETS / "logo.png",
    "screen": ASSETS / "practice.webp",
    "palette": {
        "bg": "#1c0e3e", "end": "#4b1a96", "ink": "#ffffff",
        "accent": "#5fe3c0", "muted": "#d8cdef",
    },
    "en": {
        "lines": ["Learn a song,", "one line at a time."],
        "desc": "Align your own lyrics, then loop, slow down and transpose any line.",
        "label": "Line-by-line practice",
        "detail": "Listen · Loop · Sing",
    },
    "copy": {
        "zh-Hans": {
            "lines": ["一句一句，", "唱会喜欢的歌。"],
            "desc": "导入自己的歌曲和歌词，在本机对齐，再逐句循环、放慢和换调。",
            "label": "逐句练唱",
            "detail": "聆听 · 循环 · 跟唱",
        },
        "ja": {
            "lines": ["一行ずつ、", "歌えるように。"],
            "desc": "自分の曲と歌詞を読み込み、この Mac で整列。1 行ずつ繰り返し、速度とキーを調整。",
            "label": "1 行ずつの練習",
            "detail": "聴く · 繰り返す · 歌う",
        },
        "ko": {
            "lines": ["한 줄씩,", "노래를 배워요."],
            "desc": "내 노래와 가사를 불러와 Mac에서 정렬하고, 한 줄씩 반복하며 속도와 키를 바꿔요.",
            "label": "한 줄씩 연습",
            "detail": "듣기 · 반복 · 따라 부르기",
        },
    },
    "footer": {
        "en": "Free & open source for macOS",
        "zh-Hans": "免费开源 · 适用于 macOS",
        "ja": "macOS 向け · 無料・オープンソース",
        "ko": "macOS용 무료 오픈 소스",
    },
}

# Output name per language: share-en.png, share-zh.png, share-ja.png, share-ko.png.
OUTPUTS = {"en": "share-en.png", "zh-Hans": "share-zh.png", "ja": "share-ja.png", "ko": "share-ko.png"}


def main() -> int:
    for lang, filename in OUTPUTS.items():
        out = render(PRODUCT, lang, ASSETS / filename)
        print(f"{out.relative_to(REPO)}  {out.stat().st_size:,} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
