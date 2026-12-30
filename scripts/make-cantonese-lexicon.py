#!/usr/bin/env python3
"""Build the offline Jyutping table from Rime Cantonese's chars and words dictionaries."""

from collections import Counter, defaultdict
from pathlib import Path
import argparse
import re


def load(path, word_length):
    reading_pattern = re.compile(r"[a-z]+[1-6]")
    result = defaultdict(dict)
    for line in path.read_text(encoding="utf-8").splitlines():
        cells = line.split("\t")
        if len(cells) < 2:
            continue
        word, reading = cells[:2]
        syllables = tuple(reading.split())
        if not word_length(len(word)) or len(word) != len(syllables):
            continue
        if not all(reading_pattern.fullmatch(syllable) for syllable in syllables):
            continue
        try:
            weight = float(cells[2].rstrip("%")) if len(cells) > 2 else 100
        except ValueError:
            weight = 100
        result[word][syllables] = max(weight, result[word].get(syllables, 0))
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("chars", type=Path)
    parser.add_argument("words", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    chars = load(args.chars, lambda length: length == 1)
    words = load(args.words, lambda length: 2 <= length <= 8)
    if len(chars) < 10000 or len(words) < 20000:
        parser.error("expected the complete Rime Cantonese dictionaries")

    uses = Counter(character for word in words for character in word)
    examples = {}
    for character in sorted(chars, key=lambda character: (-uses[character], character)):
        if len(chars[character]) == 1 and uses[character] > 0:
            examples.setdefault(next(iter(chars[character]))[0], character)

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", encoding="utf-8", newline="\n") as output:
        output.write("# Rime Cantonese (CanCLID), CC BY 4.0. See NOTICE.\n")
        for reading, character in sorted(examples.items()):
            output.write(f"@{reading}\t{character}\n")
        for entries in (chars, words):
            for word, readings in sorted(entries.items()):
                preferred = max(readings, key=readings.get)
                multiple = "\t+" if len(word) == 1 and len(readings) > 1 else ""
                output.write(f"{word}\t{' '.join(preferred)}{multiple}\n")


if __name__ == "__main__":
    main()
