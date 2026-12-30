#!/usr/bin/env python3
"""Exercise package-dmg.sh in an isolated fixture with signing and image tools stubbed."""

import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest


SCRIPT_DIR = Path(__file__).resolve().parent

# These tools run only in the temporary fixture. The real hash and file operations
# are used except when a test deliberately fails a single installation rename.
MOCK_TOOL = r'''
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

tool = Path(sys.argv[0]).name
args = sys.argv[1:]
failure = os.environ.get("MOCK_FAILURE", "")
app = Path(".build/SingYourWayUp.app")
if tool == "git":
    pass
elif tool == "security":
    print('1) 1234 "Developer ID Application: Test Fixture"')
elif tool == "codesign":
    if args[0] == "-dv":
        print("Authority=Developer ID Application: Test Fixture\nflags=0x10000(runtime)")
        if failure == "long-signature-output":
            # -q exits after a match; a verbose producer then fails with SIGPIPE.
            print("additional signature details\n" * 20_000)
    elif "--entitlements" in args:
        print("<key>com.apple.security.device.audio-input</key><true/>")
elif tool == "lipo":
    print("arm64")
elif tool == "ditto":
    Path(args[-1]).write_bytes(b"submitted app zip")
elif tool == "swift":
    Path(args[-1]).write_bytes(b"background")
elif tool == "dmg-python":
    if args[0:2] == ["-m", "dmgbuild"]:
        Path(args[-1]).write_bytes(b"signed candidate DMG")
elif tool == "xcrun":
    command, action, *rest = args
    if command == "notarytool":
        if action == "submit":
            print(json.dumps({"id": "app-id" if rest[0].endswith(".zip") else "dmg-id"}))
        elif action == "wait":
            status = "Invalid" if failure == rest[0] else "Accepted"
            print(json.dumps({"status": status, "id": rest[0]}))
        elif action == "log":
            Path(rest[-1]).write_text(json.dumps({"jobId": rest[0]}))
    elif command == "stapler":
        path = Path(rest[0])
        if action == "staple" and path.suffix == ".dmg":
            with path.open("ab") as stream:
                stream.write(b" stapled")
        if action == "validate" and failure == "mounted-ticket" and "mount" in path.parts:
            sys.exit(65)
elif tool == "hdiutil":
    if args[0] == "attach":
        mount = Path(args[args.index("-mountpoint") + 1])
        shutil.copytree(app, mount / app.name)
    elif args[0] == "detach":
        path = Path(args[1]) / app.name
        if path.exists():
            shutil.rmtree(path)
elif tool == "spctl":
    pass
elif tool == "shasum":
    if failure == "verify-final" and "-c" in args and Path.cwd().name == "dist":
        sys.exit(1)
    sys.exit(subprocess.run(["/usr/bin/shasum", *args]).returncode)
elif tool == "mv":
    if failure == "install-checksum" and "/candidate/" in args[-2] and args[-2].endswith(".sha256"):
        sys.exit(1)
    sys.exit(subprocess.run(["/bin/mv", *args]).returncode)
else:
    sys.exit("Unknown mock tool: " + tool)
'''


class PackageDMGTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="sywu-package-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.scripts = self.root / "scripts"
        self.scripts.mkdir()
        resources = self.root / "Resources"
        resources.mkdir()
        with (resources / "Info.plist").open("wb") as stream:
            plistlib.dump({
                "CFBundleShortVersionString": "0.1.49",
                "CFBundleVersion": "61",
                "SingYourWayUpReleaseRepository": "ixiehao/SingYourWayUp",
            }, stream)
        shutil.copy2(SCRIPT_DIR / "package-dmg.sh", self.scripts)
        shutil.copy2(SCRIPT_DIR / "legacy-environment.sh", self.scripts)
        build = self.scripts / "build-app.sh"
        build.write_text(
            '#!/bin/bash\nset -e\n'
            'app=".build/SingYourWayUp.app/Contents"\n'
            'mkdir -p "$app/MacOS" "$app/Helpers"\n'
            'cp Resources/Info.plist "$app/Info.plist"\n'
            'touch "$app/MacOS/SingYourWayUp"\n'
        )
        build.chmod(0o700)
        tools = self.root / "mock-bin"
        tools.mkdir()
        mock = tools / "mock"
        mock.write_text("#!" + sys.executable + "\n" + MOCK_TOOL)
        mock.chmod(0o700)
        for name in ("git", "security", "xcrun", "codesign", "lipo", "ditto", "swift",
                     "dmg-python", "hdiutil", "spctl", "shasum", "mv"):
            (tools / name).symlink_to(mock)
        self.output = self.root / "dist" / "release.dmg"
        self.output.parent.mkdir()
        self.checksum = self.output.with_suffix(".dmg.sha256")
        self.evidence = self.root / "evidence"
        self.environment = {key: value for key, value in os.environ.items()
                            if not key.startswith(("SINGYOURWAYUP_", "PHRASESING_"))}
        self.environment.update({
            "PATH": str(tools) + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "SINGYOURWAYUP_SIGN_IDENTITY": "Developer ID Application: Test Fixture",
            "SINGYOURWAYUP_NOTARY_PROFILE": "fixture",
            "SINGYOURWAYUP_DMG_PYTHON": str(tools / "dmg-python"),
            "SINGYOURWAYUP_DMG_OUTPUT": str(self.output),
            "SINGYOURWAYUP_NOTARY_EVIDENCE_DIR": str(self.evidence),
            "SINGYOURWAYUP_DMG_FORCE": "1",
        })
        self.old_data = b"previous verified release"
        self.output.write_bytes(self.old_data)
        self.old_checksum = self.checksum_for(self.old_data)
        self.checksum.write_text(self.old_checksum)

    def checksum_for(self, payload):
        return f"{hashlib.sha256(payload).hexdigest()}  {self.output.name}\n"

    def run_package(self, failure="", force=True):
        environment = self.environment | {"MOCK_FAILURE": failure}
        if not force:
            environment.pop("SINGYOURWAYUP_DMG_FORCE")
        return subprocess.run(
            ["/bin/bash", str(self.scripts / "package-dmg.sh")],
            env=environment, cwd=self.root, capture_output=True, text=True, timeout=30,
        )

    def verify_old_pair(self):
        self.assertEqual(self.output.read_bytes(), self.old_data)
        self.assertEqual(self.checksum.read_text(), self.old_checksum)

    def verify_cleanup(self):
        self.assertFalse(list(self.output.parent.glob(".dmg-work.*")))
        self.assertFalse(list(self.output.parent.glob(".*.lock")))
        self.assertFalse((self.root / ".build/dmg-work/package.lock").exists())

    def test_existing_pair_requires_force(self):
        result = self.run_package(force=False)
        self.assertNotEqual(result.returncode, 0)
        self.verify_old_pair()
        self.verify_cleanup()

    def test_app_or_dmg_rejection_keeps_previous_pair_and_independent_evidence(self):
        for failure in ("app-id", "dmg-id"):
            with self.subTest(failure=failure):
                result = self.run_package(failure)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.verify_old_pair()
                self.verify_cleanup()
        attempts = sorted(self.evidence.glob("attempt-*"))
        self.assertEqual(len(attempts), 2)
        self.assertTrue(all((attempt / "app-submitted.sha256").is_file() for attempt in attempts))
        self.assertEqual(sum((attempt / "submitted.sha256").is_file() for attempt in attempts), 1)

    def test_mounted_ticket_failure_keeps_previous_pair(self):
        result = self.run_package("mounted-ticket")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.verify_old_pair()
        self.verify_cleanup()

    def test_checksum_install_failure_rolls_back_both_files(self):
        result = self.run_package("install-checksum")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.verify_old_pair()
        self.verify_cleanup()

    def test_final_checksum_failure_rolls_back_both_files(self):
        result = self.run_package("verify-final")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.verify_old_pair()
        self.verify_cleanup()

    def test_checksum_install_failure_without_old_pair_leaves_no_partial_output(self):
        self.output.unlink()
        self.checksum.unlink()
        result = self.run_package("install-checksum")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertFalse(self.output.exists())
        self.assertFalse(self.checksum.exists())
        self.verify_cleanup()

    def test_signature_checks_drain_verbose_codesign_output(self):
        result = self.run_package("long-signature-output")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.output.read_bytes(), b"signed candidate DMG stapled")
        self.verify_cleanup()

    def test_success_replaces_pair_after_verification_and_preserves_evidence(self):
        result = self.run_package()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.output.read_bytes(), b"signed candidate DMG stapled")
        self.assertEqual(self.checksum.read_text(), self.checksum_for(self.output.read_bytes()))
        attempt, = self.evidence.glob("attempt-*")
        self.assertEqual((attempt / self.output.name).read_bytes(), b"signed candidate DMG")
        self.assertEqual((attempt / "final.sha256").read_text(), self.checksum.read_text())
        self.verify_cleanup()


if __name__ == "__main__":
    unittest.main()
