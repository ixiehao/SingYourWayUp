#!/usr/bin/env python3
"""Exercise the macOS localization checker with isolated, synthetic catalogs."""

from contextlib import redirect_stdout
import importlib.util
import io
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("check-localizations.py")
spec = importlib.util.spec_from_file_location("check_localizations", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

APP_STRINGS = '''/* A comment with a semicolon; and "quotes". */
"进度 %@" = "Progress: %@";
"%@ 第 %lld 行" = "%@ line %lld";
"status" = "Ready; set";
"opaque-key" = "Number: %lld";
'''
INFO_STRINGS = '"CFBundleDisplayName" = "Test App";\n'


class LocalizationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        for language in check.LANGUAGES:
            directory = self.root / f"{language}.lproj"
            directory.mkdir()
            (directory / "Localizable.strings").write_text(APP_STRINGS)
            (directory / "InfoPlist.strings").write_text(INFO_STRINGS)

    def catalog(self, language, filename="Localizable.strings"):
        return self.root / f"{language}.lproj" / filename

    def verify(self):
        output = io.StringIO()
        with redirect_stdout(output):
            status = check.check(self.root)
        return status, output.getvalue()

    def test_clean_catalogs_and_positional_reorder(self):
        self.catalog("ja").write_text(APP_STRINGS.replace("%@ line %lld", "Line %2$lld in %1$@"))
        self.assertEqual(self.verify()[0], 0)

    def test_types_mixed_indexes_and_literal_percent_rejected(self):
        self.catalog("zh-Hans").write_text(APP_STRINGS.replace("Progress: %@", "Progress: %@%"))
        self.catalog("ja").write_text(APP_STRINGS.replace("%@ line %lld", "%lld line %@"))
        self.catalog("ko").write_text(APP_STRINGS.replace("%@ line %lld", "%1$@ line %lld"))
        status, output = self.verify()
        self.assertEqual(status, 1)
        for locale in ("zh-Hans", "ja", "ko"):
            self.assertIn(f"{locale}.lproj", output)

    def test_format_types_must_match_literal_keys_even_if_all_locales_agree(self):
        for language in check.LANGUAGES:
            self.catalog(language).write_text(APP_STRINGS.replace("Progress: %@", "Progress: %lld"))
        status, output = self.verify()
        self.assertEqual(status, 1)
        self.assertIn("进度 %@", output)

    def test_invalid_positional_signatures(self):
        for value in ("%0$@", "%2$@", "%1$@ %1$@", "%@ %2$lld", "100%", "%%", "%d"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                check.signature(value)

    def test_missing_extra_and_empty_translations(self):
        self.catalog("ko").write_text(APP_STRINGS.replace('"status" = "Ready; set";', '"other" = "Else";'))
        status, output = self.verify()
        self.assertEqual(status, 1)
        self.assertIn("status", output)
        self.assertIn("other", output)
        self.catalog("ko").write_text(APP_STRINGS)
        self.catalog("en").write_text(APP_STRINGS.replace("Ready; set", " "))
        with self.assertRaisesRegex(ValueError, "empty or non-string"):
            self.verify()

    def test_duplicate_openstep_keys_not_silently_collapsed(self):
        for duplicate in ('"status" = "Again";', '"st\\U0061tus" = "Again";'):
            with self.subTest(duplicate=duplicate):
                self.catalog("en").write_text(APP_STRINGS + duplicate)
                with self.assertRaisesRegex(ValueError, "duplicate keys"):
                    self.verify()

    def test_utf16_and_escaped_values(self):
        self.catalog("ja").write_bytes(
            APP_STRINGS.replace("Ready; set", 'Ready; \\"quoted\\"').encode("utf-16")
        )
        self.assertEqual(self.verify()[0], 0)

    def test_xml_and_binary_catalogs(self):
        xml = b'<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>a</key><string>x</string><key>a</key><string>y</string></dict></plist>'
        self.catalog("en").write_bytes(xml)
        with self.assertRaisesRegex(ValueError, "duplicate translation key"):
            check.load_catalog(self.catalog("en"))
        self.catalog("en").write_bytes(plistlib.dumps({"key": "value"}, fmt=plistlib.FMT_BINARY))
        self.assertEqual(check.load_catalog(self.catalog("en")), {"key": "value"})

    def test_missing_file_and_missing_locale_fail_cli(self):
        self.catalog("ko", "InfoPlist.strings").unlink()
        command = [sys.executable, "-B", str(SCRIPT), "--resources", str(self.root)]
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("InfoPlist.strings", result.stdout)
        self.catalog("ko").unlink()
        self.catalog("ko").parent.rmdir()
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("locale directories differ", result.stdout)


if __name__ == "__main__":
    unittest.main()
