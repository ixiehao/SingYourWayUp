#!/usr/bin/env python3
"""Verify the four macOS translation catalogs without building the app."""

import argparse
import plistlib
import re
import subprocess
from pathlib import Path

LANGUAGES = {"en", "zh-Hans", "ja", "ko"}
ARGUMENT = re.compile(r"%(?:(\d+)\$)?(@|lld)")
STRINGS_TOKEN = re.compile(r'"(?:\\[\s\S]|[^"\\])*"|/\*.*?\*/|//[^\r\n]*|;', re.S)


class UniqueCatalog(dict):
    def __setitem__(self, key, value):
        if key in self:
            raise ValueError(f"duplicate translation key {key!r}")
        super().__setitem__(key, value)


def signature(value):
    matches = list(ARGUMENT.finditer(value))
    if "%" in ARGUMENT.sub("", value):
        raise ValueError("unexpected percent or unsupported format specifier")
    indexed = [index for index, _ in (match.groups() for match in matches)]
    if any(indexed):
        if not all(indexed):
            raise ValueError("mixed positional and sequential format arguments")
        positions = [int(index) for index in indexed]
        if sorted(positions) != list(range(1, len(positions) + 1)):
            raise ValueError("invalid positional format arguments")
    else:
        positions = range(1, len(matches) + 1)
    return sorted((position, match.group(2)) for position, match in zip(positions, matches))


def load_catalog(path):
    raw = path.read_bytes()
    if raw.startswith(b"bplist00"):
        catalog = plistlib.loads(raw, dict_type=UniqueCatalog)
    else:
        text = raw.decode("utf-16" if raw.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8-sig")
        if text.lstrip().startswith(("<?xml", "<!DOCTYPE", "<plist")):
            catalog = plistlib.loads(raw, dict_type=UniqueCatalog)
        else:
            data = subprocess.check_output(
                ["/usr/bin/plutil", "-convert", "xml1", "-o", "-", str(path)]
            )
            catalog = plistlib.loads(data)
            # plutil accepts duplicate OpenStep keys and discards earlier values.
            # Count entry terminators outside quoted strings and comments instead.
            entry_count = sum(match.group() == ";" for match in STRINGS_TOKEN.finditer(text))
            if not isinstance(catalog, dict) or entry_count != len(catalog):
                raise ValueError(f"{path}: duplicate keys or invalid strings entry count")
    if not isinstance(catalog, dict) or not catalog:
        raise ValueError(f"{path}: expected nonempty strings dictionary")
    if any(not isinstance(value, str) or not value.strip() for value in catalog.values()):
        raise ValueError(f"{path}: empty or non-string translation")
    return catalog


def check(resources):
    errors = []
    locales = {path.stem for path in resources.glob("*.lproj") if path.is_dir()}
    if locales != LANGUAGES:
        raise ValueError(f"locale directories differ: {sorted(locales ^ LANGUAGES)}")
    counts = []
    for filename in ("Localizable.strings", "InfoPlist.strings"):
        english = load_catalog(resources / "en.lproj" / filename)
        counts.append(len(english))
        for language in sorted(LANGUAGES):
            path = resources / f"{language}.lproj" / filename
            catalog = load_catalog(path)
            if catalog.keys() != english.keys():
                errors.append(f"{path}: key mismatch {sorted(catalog.keys() ^ english.keys())}")
            for key in sorted(catalog.keys() & english.keys()):
                try:
                    expected = signature(key) if filename == "Localizable.strings" and "%" in key else signature(english[key])
                    if signature(catalog[key]) != expected:
                        errors.append(f"{path}: format argument mismatch for {key!r}")
                except ValueError as error:
                    errors.append(f"{path}: {key!r}: {error}")
    for error in errors:
        print(error)
    if errors:
        return 1
    print(f"Verified {counts[0]} app strings and {counts[1]} InfoPlist strings in {len(LANGUAGES)} languages.")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resources", type=Path, default=Path(__file__).resolve().parents[1] / "Resources")
    args = parser.parse_args()
    try:
        return check(args.resources)
    except (OSError, ValueError, subprocess.CalledProcessError, plistlib.InvalidFileException) as error:
        print(error)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
