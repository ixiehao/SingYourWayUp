"""Compatibility readers for historical local automation and design assets."""
import os
from pathlib import Path

LEGACY_LRC_MARKER = b"[phrasesing:1:"
LEGACY_LOGO_GROUP = "PhraseSing-Logo-Editable"
LEGACY_BENCHMARK_LOCK = "phrasesing-whisper-benchmark.lock"


def environment(values=None):
    values = os.environ if values is None else values
    prefix = "PHRASESING_"
    result = {key: value for key, value in values.items() if not key.startswith(prefix)}
    for key, value in values.items():
        if key.startswith(prefix):
            result.setdefault("SINGYOURWAYUP_" + key[len(prefix):], value)
    return result


def profile(application_support=None, values=None):
    values = environment(values)
    if "SINGYOURWAYUP_DATA_DIR" in values:
        return Path(values["SINGYOURWAYUP_DATA_DIR"])
    parent = application_support or Path.home() / "Library/Application Support"
    current, previous = parent / "SingYourWayUp", parent / "PhraseSing"
    has_library = not (current / "Library.json").exists() and (previous / "Library.json").exists()
    return previous if has_library or (not current.exists() and previous.exists()) else current
