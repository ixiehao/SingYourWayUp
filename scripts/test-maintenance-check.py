#!/usr/bin/env python3
"""Regression cases for the offline maintenance checker."""

import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).with_name("maintenance-check.py")
spec = importlib.util.spec_from_file_location("maintenance_check", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

LOG = """Test Suite 'All tests' started at t.
Test Case '-[T testOne]' started.
Test Case '-[T testOne]' passed (0.01 seconds).
Test Case '-[T testTwo]' started.
Test Case '-[T testTwo]' skipped (0.0 seconds).
Test Suite 'All tests' passed at t.
 Executed 2 tests, with 1 test skipped and 0 failures (0 unexpected) in 0.1 seconds
◇ Test run started.
✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.
"""


class MaintenanceTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def write(self, name, data):
        file = self.root / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(data)
        return file

    def test_complete_xctest_and_case_counts(self):
        result = check.swift_counts(self.write("swift.log", LOG))
        self.assertEqual(result, {"total": 2, "skipped": 1, "failures": 0, "passed": 1})

    def test_reject_incomplete_selected_duplicate_or_inconsistent_log(self):
        for invalid in (
            LOG[:LOG.index("Test Suite 'All tests' passed")],
            LOG.replace("All tests", "Selected tests"),
            LOG + LOG,
            LOG.replace("Executed 2 tests", "Executed 3 tests"),
            LOG.replace("testTwo", "testOne"),
            LOG.replace("1 test skipped", "2 tests skipped"),
            LOG.replace("0 tests in 0 suites", "1 test in 1 suite"),
            LOG[:LOG.index("✔")],
            LOG.replace("0 suites passed", "0 suites failed"),
            LOG + "◇ Test run started.\n✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.\n",
            LOG.replace("◇ Test run started.\n", ""),
            LOG.replace("Test Case '-[T testOne]' started.\n", "").replace(
                "Test Case '-[T testOne]' passed (0.01 seconds).", "Test Case '-[T testOne]' passed (0.01 seconds).\nTest Case '-[T testOne]' started."),
        ):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                check.swift_counts(self.write("invalid.log", invalid))

    def test_failed_xctest_is_not_reported_as_success(self):
        log = LOG.replace("passed (0.01", "failed (0.01").replace("All tests' passed", "All tests' failed").replace("0 failures", "1 failure")
        result = check.swift_counts(self.write("failed.log", log))
        self.assertEqual(result["failures"], 1)
        self.assertEqual(result["passed"], 0)

    def test_packaging_requires_one_completed_unskipped_run(self):
        passed = self.write("pack.log", "..\nRan 2 tests in 0.2s\n\nOK\n")
        self.assertTrue(check.packaging_counts(passed)["all_passed"])
        for ending in ("FAILED (failures=1)", "OK (skipped=1)"):
            file = self.write("pack.log", f"..\nRan 2 tests in 0.2s\n\n{ending}\n")
            self.assertFalse(check.packaging_counts(file)["all_passed"])
        with self.assertRaises(ValueError):
            check.packaging_counts(self.write("pack.log", "Ran 2 tests in 0.2s\n"))
        self.assertFalse(check.packaging_counts(self.write("pack.log", "Ran 2 tests in 0.2s\n\nOK\nRunner failed\n"))["all_passed"])

    def test_manifest_create_verify_and_refuse_overwrite(self):
        self.write("one.txt", "one")
        self.write("unicode/测试.txt", "two")
        manifest = self.root / "index.json"
        self.assertTrue(check.create_manifest(self.root, manifest.name)["passed"])
        before = manifest.read_bytes()
        with self.assertRaises(FileExistsError):
            check.create_manifest(self.root, manifest.name)
        self.assertEqual(manifest.read_bytes(), before)
        self.assertTrue(check.verify_manifest(manifest)["passed"])

    def test_manifest_reports_missing_extra_and_changed(self):
        one = self.write("one", "one")
        two = self.write("two", "two")
        check.create_manifest(self.root, "index.json")
        one.write_text("new")
        two.unlink()
        self.write("three", "three")
        result = check.verify_manifest(self.root / "index.json")
        self.assertEqual((result["changed"], result["missing"], result["extra"]),
                         (["one"], ["two"], ["three"]))
        self.assertFalse(result["passed"])

    def test_failed_manifest_creation_removes_only_own_output(self):
        self.write("one", "one")
        target = self.root / "index.json"
        verify = check.verify_manifest

        def changed(path):
            self.write("two", "two")
            return verify(path)

        with patch.object(check, "verify_manifest", side_effect=changed):
            self.assertFalse(check.create_manifest(self.root, target.name)["passed"])
        self.assertFalse(target.exists())
        self.assertTrue((self.root / "two").exists())

        def replaced(path):
            replacement = self.write("replacement", "other invocation")
            replacement.replace(path)
            return {"passed": False}

        with patch.object(check, "verify_manifest", side_effect=replaced):
            self.assertFalse(check.create_manifest(self.root, target.name)["passed"])
        self.assertEqual(target.read_text(), "other invocation")

    def test_manifest_rejects_unsafe_duplicate_or_symlink(self):
        path = self.write("a", "a")
        entry = {"path": "a", "bytes": 1, "sha256": check.file_hash(path)}
        for entries in ([dict(entry, path="../escape")], [entry, entry],
                        [dict(entry, path="/absolute")], [dict(entry, size=2)], [None]):
            with self.subTest(entries=entries), self.assertRaises(ValueError):
                check.verify_manifest(self.write("index.json", json.dumps(entries)))
        self.write("index.json", json.dumps([entry]))
        (self.root / "alias").symlink_to(path)
        with self.assertRaises(ValueError):
            check.verify_manifest(self.root / "index.json")

    def test_legacy_bytes_manifest_supported(self):
        path = self.write("a", "abc")
        manifest = self.write("index.json", json.dumps([
            {"path": "a", "bytes": 3, "sha256": check.file_hash(path)}
        ]))
        self.assertTrue(check.verify_manifest(manifest)["passed"])

    def public_fixture(self):
        released = check.counts(2, 1, 0)
        source = check.counts(3, 1, 0)
        claims = {
            "en": "v1.2.3: 2 Swift tests total, 1 skipped, 0 failed; source: 3 Swift tests total, 1 skipped, 0 failed.",
            "zh": "正式发布版 v1.2.3 Swift 测试共 2 项，跳过 1 项，失败 0 项；源码 Swift 测试共 3 项，跳过 1 项，失败 0 项。",
            "ja": "v1.2.3 のSwift テストは計 2 件、1 件スキップ、失敗 0 件。ソースの Swift テストは計 3 件、1 件スキップ、失敗 0 件。",
            "ko": "v1.2.3 Swift 테스트 총 2개, 1개 건너뜀, 실패 0개. 소스 Swift 테스트 총 3개, 1개 건너뜀, 실패 0개.",
        }
        readme = self.write(
            "README.md",
            "The latest release is **1.2.3**.\n" + claims["en"] +
            " All 1 packaging regression tests also passed.\n正式发布版 1.2.3 " +
            claims["zh"] + " 另有 1 项打包回归测试通过。\n"
        )
        for prefix, language in check.LANGUAGES.items():
            self.write(f"website/{prefix}index.md", claims[language])
            self.write(f"website/{prefix}index.html", claims[language] +
                       '\n<script type="application/ld+json">{"@graph": [{"@type": "SoftwareApplication", "softwareVersion": "1.2.3"}]}</script>')
        self.write("website/llms.txt", claims["en"])
        return released, source, claims, readme

    def test_public_claims_distinguish_released_and_source_counts(self):
        released, source, claims, readme = self.public_fixture()
        self.assertEqual(check.check_public(self.root, "1.2.3", released, source, 1)["errors"], [])
        readme.write_text(readme.read_text().replace("All 1 packaging", "All 2 packaging"))
        self.assertTrue(check.check_public(self.root, "1.2.3", released, source, 1)["errors"])
        self.write("website/zh/index.md", claims["zh"].replace("共 3 项", "共 2 项"))
        errors = check.check_public(self.root, "1.2.3", released, source, 1)["errors"]
        self.assertTrue(any("website/zh/index.md" in error for error in errors))

    def test_exact_release_version_not_prefix(self):
        released, source, claims, readme = self.public_fixture()
        readme.write_text(readme.read_text().replace("v1.2.3", "v1.2.30"))
        self.write("website/ja/index.md", claims["ja"].replace("v1.2.3", "v1.2.30"))
        errors = check.check_public(self.root, "1.2.3", released, source, 1)["errors"]
        self.assertTrue(any("README.md (en) missing release version" in error for error in errors))
        self.assertTrue(any("website/ja/index.md missing version" in error for error in errors))

    def test_visible_html_claim_and_valid_software_application_required(self):
        released, source, claims, _ = self.public_fixture()
        page = self.root / "website/index.html"
        original = page.read_text()
        for invalid in (
            original.replace(claims["en"], f"<!--{claims['en']}-->"),
            original.replace('"softwareVersion": "1.2.3"', '"softwareVersion": "1.2.4"'),
            original.replace('"SoftwareApplication"', '"WebSite"'),
            original.replace('"softwareVersion":', '"softwareVersion"'),
            original.replace('application/ld+json', 'text/plain'),
        ):
            with self.subTest(invalid=invalid):
                page.write_text(invalid)
                errors = check.check_public(self.root, "1.2.3", released, source, 1)["errors"]
                self.assertTrue(any("website/index.html" in error for error in errors))

    def test_historical_receipt_checks_all_nine_resources(self):
        self.public_fixture()
        entries = []
        for path in sorted((self.root / "website").rglob("*")):
            if path.is_file():
                digest = check.file_hash(path)
                entries.append({"path": path.relative_to(self.root / "website").as_posix(),
                                "curlExit": 0, "matches": True, "localSHA256": digest, "onlineSHA256": digest})
        receipt = self.write("receipt.json", json.dumps(entries))
        self.assertTrue(check.verify_online_receipt(self.root, receipt)["passed"])
        self.write("website/llms.txt", "changed")
        self.assertEqual(check.verify_online_receipt(self.root, receipt)["mismatches"], ["llms.txt"])
        receipt.write_text(json.dumps(entries[:-1] + [entries[0]]))
        with self.assertRaises(ValueError):
            check.verify_online_receipt(self.root, receipt)

    def test_dmg_checksum_is_bound_to_filename_and_bytes(self):
        name = "SingYourWayUp-0.1.49-Mac-AppleSilicon-Notarized.dmg"
        artifact = self.write(name, "mock disk image")
        checksum = self.write(name + ".sha256", f"{check.file_hash(artifact)}  {name}\n")
        self.assertTrue(check.verify_dmg(artifact, "0.1.49")["passed"])
        with self.assertRaises(ValueError):
            check.verify_dmg(artifact, "0.1.50")
        checksum.write_text(f"{check.file_hash(artifact)}  other.dmg\n")
        with self.assertRaises(ValueError):
            check.verify_dmg(artifact, "0.1.49")
        checksum.write_text(f"{check.file_hash(artifact)}  {name}\n")
        artifact.write_text("different image")
        self.assertFalse(check.verify_dmg(artifact, "0.1.49")["passed"])


if __name__ == "__main__":
    unittest.main()
