#!/usr/bin/env python3
"""Run the optional Qwen comparison on local paired WAV and truth JSON files."""
import argparse
import hashlib
import json
import os
import resource
import time
from pathlib import Path

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TRANSFORMERS_OFFLINE"] = "1"

WEIGHT_HASH = "630bcfbaccf2635940bbe94ad5475fd60ee4f47259b62d36deff806d60bcf24c"
LANGUAGES = {"zh": "Chinese", "ja": "Japanese", "en": "English", "ko": "Korean"}


def measure(model, audio, lines, language):
    source_text = "\n".join(line["text"] for line in lines)
    aligned = model.generate(audio=str(audio), text=source_text, language=language)
    processor = model.aligner_processor
    expected = processor.encode_timestamp(source_text, language)[0]
    row_tokens = [processor.encode_timestamp(line["text"], language)[0] for line in lines]
    items = aligned.items
    boundaries = []
    offset = 0
    for line, tokens in zip(lines, row_tokens):
        right = offset + len(tokens)
        item_words = [item.text for item in items[offset:right]]
        if tokens and item_words == tokens and expected[offset:right] == tokens:
            start, end = items[offset].start_time, items[right - 1].end_time
            if end >= start + 0.04:
                boundaries.append({"start": start, "end": end, "startError": abs(start - line["start"]),
                                   "endError": abs(end - line["end"])})
            else:
                boundaries.append({})
        else:
            boundaries.append({})
        offset = right
    return boundaries


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", type=Path)
    parser.add_argument("fixtures", type=Path)
    args = parser.parse_args()
    model_path = args.model.resolve()
    with (model_path / "model.safetensors").open("rb") as handle:
        if hashlib.file_digest(handle, "sha256").hexdigest() != WEIGHT_HASH:
            raise SystemExit("Model hash mismatch")
    from mlx_audio.stt.utils import load
    checkpoint = time.perf_counter()
    model = load(str(model_path))
    print(f"Model loaded in {time.perf_counter() - checkpoint:.2f}s", flush=True)
    report = {}
    for audio in sorted(args.fixtures.glob("*.wav")):
        truth = audio.with_suffix(".json")
        if not truth.is_file():
            continue
        lines = json.loads(truth.read_text())
        language = LANGUAGES[lines[0]["language"]]
        started = time.perf_counter()
        try:
            rows = measure(model, audio, lines, language)
            report[audio.stem] = rows
            print(f"{audio.stem}: {sum(bool(row) for row in rows)}/{len(rows)} returned in "
                  f"{time.perf_counter() - started:.2f}s", flush=True)
        except (ValueError, RuntimeError, ImportError) as error:
            report[audio.stem] = [{} for _ in lines]
            print(f"{audio.stem}: {type(error).__name__}: {error}", flush=True)
    path = args.fixtures / "qwen-report.json"
    path.write_text(json.dumps(report, indent=2, sort_keys=True), encoding="utf-8")
    print(f"Peak resident memory {resource.getrusage(resource.RUSAGE_SELF).ru_maxrss} bytes", flush=True)


if __name__ == "__main__":
    main()
