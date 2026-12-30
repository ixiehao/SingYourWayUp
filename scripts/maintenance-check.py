#!/usr/bin/env python3
"""Offline review of SingYourWayUp test logs, release facts and evidence archives."""

import argparse
from collections import Counter
import hashlib
from html.parser import HTMLParser
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import subprocess
import sys
import tempfile


PROJECT = Path(__file__).resolve().parent.parent
LANGUAGES = {"": "en", "zh/": "zh", "ja/": "ja", "ko/": "ko"}
CLAIMS = {
    "en": r"(\d+) Swift tests[^.\n;]*?\b(\d+) skipped[^.\n;]*?\b(\d+) fail(?:ed|ures)\b",
    "zh": r"Swift\s*测试(?:基线)?\s*共\s*(\d+)\s*项，跳过\s*(\d+)\s*项，失败\s*(\d+)\s*项",
    "ja": r"Swift\s*テストは計\s*(\d+)\s*件、\s*(\d+)\s*件スキップ、失敗\s*(\d+)\s*件",
    "ko": r"Swift\s*테스트(?:는)?\s*총\s*(\d+)\s*개,\s*(\d+)\s*개 건너뜀, 실패\s*(\d+)\s*개",
}


def file_hash(path):
    with path.open("rb") as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
        return digest.hexdigest()


def counts(total, skipped, failures):
    if total <= 0 or min(skipped, failures) < 0 or skipped > total:
        raise ValueError("Invalid test counts")
    return {"total": total, "skipped": skipped, "failures": failures}


def swift_counts(path):
    text = path.read_text(encoding="utf-8")
    starts = list(re.finditer(r"^Test Suite 'All tests' started at .+$", text, re.M))
    summaries = list(re.finditer(
        r"^Test Suite 'All tests' (passed|failed) at .+\n\s*"
        r"Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?"
        r"(\d+) failures? \(\d+ unexpected\)", text, re.M
    ))
    if len(starts) != 1 or len(summaries) != 1 or starts[0].end() >= summaries[0].start():
        raise ValueError("Expected exactly one complete XCTest All tests run")
    state, total, skipped, failures = summaries[0].groups()
    result = counts(int(total), int(skipped or 0), int(failures))
    cases = list(re.finditer(r"^Test Case '([^']+)' (started\.|(?:passed|skipped|failed) \()", text, re.M))
    if any(not starts[0].end() <= case.start() < summaries[0].start() for case in cases):
        raise ValueError("Test case records outside the XCTest run")
    started = []
    finished = []
    active = set()
    for case in cases:
        name, event = case.groups()
        if event == "started.":
            if name in active:
                raise ValueError("Duplicate active XCTest case")
            active.add(name)
            started.append(name)
        else:
            if name not in active:
                raise ValueError("XCTest case completed before it began")
            active.remove(name)
            finished.append((name, event.split()[0]))
    labels = Counter(label for _, label in finished)
    if (len(started) != result["total"] or len(set(started)) != len(started)
            or Counter(started) != Counter(name for name, _ in finished)
            or labels["skipped"] != result["skipped"]
            or (result["failures"] == 0) != (labels["failed"] == 0)
            or (state == "passed") != (result["failures"] == 0)):
        raise ValueError("XCTest suite summary disagrees with case records")
    testing_starts = list(re.finditer(r"^.*Test run started\.$", text, re.M))
    testing_results = list(re.finditer(r"^.*Test run with (\d+) tests?(?: in \d+ suites?)? (passed|failed) after .+$", text, re.M))
    if testing_starts or testing_results:
        if (len(testing_starts) != 1 or len(testing_results) != 1
                or not summaries[0].end() < testing_starts[0].start() < testing_results[0].start()):
            raise ValueError("Incomplete or duplicate Swift Testing trailer")
        if testing_results[0].groups() != ("0", "passed"):
            raise ValueError("Nonzero or failed Swift Testing results require a separate count")
    result["passed"] = labels["passed"]
    return result


def packaging_counts(path):
    text = path.read_text(encoding="utf-8")
    runs = re.findall(r"^Ran (\d+) tests? in [\d.]+s$", text, re.M)
    endings = re.findall(r"^Ran \d+ tests? in [\d.]+s\n\s*\n(OK|FAILED)(?: \(([^\n]+)\))?$", text, re.M)
    if len(runs) != 1 or len(endings) != 1 or int(runs[0]) <= 0:
        raise ValueError("Expected one complete unittest run")
    state, details = endings[0]
    return {"total": int(runs[0]), "all_passed": state == "OK" and not details and text.rstrip().endswith("\nOK")}


def claim_triples(text, language):
    return [tuple(map(int, values)) for values in re.findall(CLAIMS[language], text)]


class PublicPage(HTMLParser):
    def __init__(self, document):
        super().__init__()
        self.visible = []
        self.metadata = []
        self.hidden = None
        self.feed(document)
        self.close()

    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style"):
            self.hidden = "jsonld" if tag == "script" and dict(attrs).get("type") == "application/ld+json" else tag

    def handle_endtag(self, tag):
        if tag in ("script", "style"):
            self.hidden = None

    def handle_data(self, data):
        if self.hidden == "jsonld":
            self.metadata.append(json.loads(data))
        elif not self.hidden:
            self.visible.append(data)

    def versions(self):
        versions = []
        for document in self.metadata:
            nodes = document.get("@graph", [document]) if isinstance(document, dict) else []
            versions.extend(node.get("softwareVersion") for node in nodes
                            if isinstance(node, dict) and node.get("@type") == "SoftwareApplication")
        return versions


def check_public(root, release, released_counts, source_counts, package_count):
    expected = [tuple(released_counts[key] for key in ("total", "skipped", "failures")),
                tuple(source_counts[key] for key in ("total", "skipped", "failures"))]
    errors = []
    release_ref = re.compile(rf"(?<![\w.])v{re.escape(release)}(?!\w|\.\d)")
    readme = (root / "README.md").read_text(encoding="utf-8")
    for language, package_pattern in [
        ("en", r"All (\d+) packaging regression tests also passed"),
        ("zh", r"另有\s*(\d+)\s*项打包回归测试通过"),
    ]:
        triples = claim_triples(readme, language)
        if triples != expected:
            errors.append(f"README.md ({language}) Swift counts {triples} != {expected}")
        if not any(release_ref.search(line) and claim_triples(line, language) == expected
                   for line in readme.splitlines()):
            errors.append(f"README.md ({language}) missing release version {release} in test claim")
        packages = re.findall(package_pattern, readme)
        if packages != [str(package_count)]:
            errors.append(f"README.md ({language}) packaging count {packages} != {package_count}")
    latest = re.findall(r"The latest release is \*\*([^*]+)\*\*", readme)
    if latest != [release] or not re.search(rf"正式发布版\s+{re.escape(release)}(?!\w|\.\d)", readme):
        errors.append(f"README.md release version does not match {release}")

    paths = [f"{prefix}index.{ext}" for prefix in LANGUAGES for ext in ("html", "md")]
    for name in [*paths, "llms.txt"]:
        document = (root / "website" / name).read_text(encoding="utf-8")
        language = LANGUAGES.get(name.rpartition("/")[0] + "/", "en")
        if name.endswith(".html"):
            try:
                page = PublicPage(document)
                if page.versions() != [release]:
                    errors.append(f"website/{name} softwareVersion {page.versions()} != {release}")
                document = "\n".join(page.visible)
            except (ValueError, TypeError) as error:
                errors.append(f"website/{name} invalid JSON-LD: {error}")
        triples = claim_triples(document, language)
        if triples != expected:
            errors.append(f"website/{name} Swift counts {triples} != {expected}")
        if not any(release_ref.search(line) and claim_triples(line, language)
                   for line in document.splitlines()):
            errors.append(f"website/{name} missing version {release} in test claim")
    return {"files_checked": 10, "errors": errors}


def archive_files(root, manifest_name):
    if root.is_symlink() or not root.is_dir():
        raise ValueError(f"Expected a real archive directory: {root}")
    files = {}
    for path in sorted(root.rglob("*")):
        name = path.relative_to(root).as_posix()
        if path.is_symlink():
            raise ValueError(f"Symlink in archive: {name}")
        if name == manifest_name:
            if not path.is_file():
                raise ValueError("Manifest path is not a regular file")
            continue
        if path.is_file():
            files[name] = path
        elif not path.is_dir():
            raise ValueError(f"Non-regular archive entry: {name}")
    return files


def snapshot(path):
    before = path.stat()
    digest = file_hash(path)
    after = path.stat()
    if (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) != (
            after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
        raise ValueError(f"File changed during hashing: {path.name}")
    return {"size": after.st_size, "sha256": digest}


def verify_manifest(path):
    root = path.parent
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"Expected a regular manifest: {path}")
    entries = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(entries, list) or not entries:
        raise ValueError("Expected a nonempty manifest list")
    expected = {}
    for entry in entries:
        if not isinstance(entry, dict) or not isinstance(entry.get("path"), str):
            raise ValueError("Expected a manifest entry with a string path")
        name = entry["path"]
        parts = PurePosixPath(name)
        if (not name or parts.is_absolute() or ".." in parts.parts
                or parts.as_posix() != name or name == path.name or name in expected):
            raise ValueError(f"Unsafe or duplicate manifest path: {name}")
        size = entry.get("size", entry.get("bytes"))
        digest = entry["sha256"]
        if type(size) is not int or size < 0 or not isinstance(digest, str) or not re.fullmatch(r"[a-f0-9]{64}", digest):
            raise ValueError(f"Invalid manifest entry: {name}")
        if "size" in entry and "bytes" in entry and entry["size"] != entry["bytes"]:
            raise ValueError(f"Conflicting size fields: {name}")
        expected[name] = {"size": size, "sha256": digest}
    actual = archive_files(root, path.name)
    missing = sorted(expected.keys() - actual.keys())
    extra = sorted(actual.keys() - expected.keys())
    changed = [name for name in sorted(expected.keys() & actual.keys())
               if snapshot(actual[name]) != expected[name]]
    return {"manifest": str(path), "entries": len(expected), "missing": missing,
            "extra": extra, "changed": changed, "passed": not (missing or extra or changed)}


def create_manifest(root, name):
    if Path(name).name != name or name in ("", ".", ".."):
        raise ValueError("Manifest name must be a single filename in the archive")
    target = root / name
    if target.exists() or target.is_symlink():
        raise FileExistsError(f"Refusing to overwrite {target}")
    files = archive_files(root, name)
    if not files:
        raise ValueError("Cannot archive an empty directory")
    entries = [{"path": key, **snapshot(path)} for key, path in files.items()]
    payload = json.dumps(entries, ensure_ascii=False, indent=2) + "\n"
    # The temporary file is removed on either outcome. link() never replaces an
    # existing destination, including one created by a concurrent invocation.
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=root,
                                     prefix=".evidence-", delete=True) as temporary:
        temporary.write(payload)
        temporary.flush()
        os.fsync(temporary.fileno())
        created = os.fstat(temporary.fileno())
        os.link(temporary.name, target)
    result = None
    try:
        result = verify_manifest(target)
        return result
    finally:
        if result is None or not result["passed"]:
            # Remove only our unchanged publication after a failed verification.
            # Never remove a replacement created by another invocation.
            try:
                current = target.lstat()
                if (current.st_dev, current.st_ino, current.st_size, current.st_mtime_ns) == (
                        created.st_dev, created.st_ino, created.st_size, created.st_mtime_ns):
                    target.unlink()
            except FileNotFoundError:
                pass


def verify_dmg(path, version):
    expected_name = f"SingYourWayUp-{version}-Mac-AppleSilicon-Notarized.dmg"
    if path.name != expected_name or path.is_symlink() or not path.is_file():
        raise ValueError(f"Expected regular DMG named {expected_name}")
    sidecar = path.with_name(path.name + ".sha256")
    if sidecar.is_symlink() or not sidecar.is_file():
        raise ValueError(f"Missing regular checksum file for {path.name}")
    fields = sidecar.read_text(encoding="utf-8").split()
    if len(fields) != 2 or fields[1] != path.name or not re.fullmatch(r"[a-fA-F0-9]{64}", fields[0]):
        raise ValueError(f"Malformed or mismatched checksum filename for {path.name}")
    actual = snapshot(path)
    return {"name": path.name, **actual, "passed": actual["sha256"] == fields[0].lower()}


def git(root, *args):
    return subprocess.check_output(["git", "-C", str(root), *args], text=True).strip()


def verify_online_receipt(root, receipt):
    data = json.loads(receipt.read_text(encoding="utf-8"))
    expected = {f"{prefix}index.{ext}" for prefix in LANGUAGES for ext in ("html", "md")}
    expected.add("llms.txt")
    names = [entry["path"] for entry in data]
    if len(names) != len(expected) or set(names) != expected:
        raise ValueError("Expected the historical receipt for all nine website resources")
    mismatches = [entry["path"] for entry in data
                  if entry["curlExit"] != 0 or entry["matches"] is not True
                  or entry["localSHA256"] != entry["onlineSHA256"]
                  or file_hash(root / "website" / entry["path"]) != entry["onlineSHA256"]]
    return {"historical_receipt_only": True, "resources": len(data),
            "mismatches": mismatches, "passed": not mismatches}


def review(args):
    released = counts(*map(int, args.release_tests.split("/")))
    source = swift_counts(args.swift_log)
    packaging = packaging_counts(args.packaging_log)
    with (args.root / "Resources/Info.plist").open("rb") as stream:
        plist = plistlib.load(stream)
    version = plist["CFBundleShortVersionString"]
    public = check_public(args.root, args.release_version, released, source, packaging["total"])
    result = {"release_version": args.release_version,
              "release_tests_reported": released,
              "working_source_version": version, "working_source_build": plist["CFBundleVersion"],
              "source_tests": source, "packaging_tests": packaging, "public_facts": public,
              "artifacts": {}, "manifests": []}
    if args.release_dmg:
        result["artifacts"]["released"] = verify_dmg(args.release_dmg, args.release_version)
    if args.candidate_dmg:
        result["artifacts"]["candidate"] = verify_dmg(args.candidate_dmg, version)
    for manifest in args.manifest:
        result["manifests"].append(verify_manifest(manifest))
    if args.online_receipt:
        result["online_receipt"] = verify_online_receipt(args.root, args.online_receipt)
    if args.candidate_ref:
        head = git(args.root, "rev-parse", "HEAD")
        candidate = git(args.root, "rev-parse", "--verify", "--end-of-options", f"{args.candidate_ref}^{{commit}}")
        head_tree = git(args.root, "rev-parse", f"{head}^{{tree}}")
        candidate_tree = git(args.root, "rev-parse", f"{candidate}^{{tree}}")
        result["commits"] = {"head": head, "candidate": candidate,
                             "same_committed_tree": head_tree == candidate_tree,
                             "working_tree_clean": not git(args.root, "status", "--porcelain")}
    result["passed"] = (released["failures"] == 0 and source["failures"] == 0
                        and packaging["all_passed"] and not public["errors"]
                        and all(item["passed"] for item in result["artifacts"].values())
                        and all(item["passed"] for item in result["manifests"])
                        and result.get("online_receipt", {"passed": True})["passed"]
                        and result.get("commits", {"same_committed_tree": True})["same_committed_tree"])
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    audit = sub.add_parser("review", help="Compare existing logs, local public facts and optional evidence")
    audit.add_argument("--root", type=Path, default=PROJECT)
    audit.add_argument("--release-version", required=True, help="Known released version, separate from working source")
    audit.add_argument("--release-tests", required=True, help="Reported release baseline: total/skipped/failures")
    audit.add_argument("--swift-log", type=Path, required=True)
    audit.add_argument("--packaging-log", type=Path, required=True)
    audit.add_argument("--release-dmg", type=Path)
    audit.add_argument("--candidate-dmg", type=Path)
    audit.add_argument("--candidate-ref", help="Compare the local candidate and HEAD committed trees")
    audit.add_argument("--online-receipt", type=Path, help="Verify a previously saved nine-resource receipt against local site files")
    audit.add_argument("--manifest", type=Path, action="append", default=[])
    verify = sub.add_parser("verify-manifest", help="Verify archived hashes, including missing and added files")
    verify.add_argument("manifests", type=Path, nargs="+")
    create = sub.add_parser("create-manifest", help="Create a new manifest without replacing an existing one")
    create.add_argument("directory", type=Path)
    create.add_argument("--name", default="证据SHA256清单.json")
    args = parser.parse_args()
    try:
        if args.command == "review":
            result = review(args)
        elif args.command == "verify-manifest":
            manifests = [verify_manifest(path) for path in args.manifests]
            result = {"manifests": manifests, "passed": all(item["passed"] for item in manifests)}
        else:
            result = create_manifest(args.directory, args.name)
    except (OSError, ValueError, TypeError, KeyError, subprocess.CalledProcessError) as error:
        result = {"passed": False, "error": str(error)}
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0 if result["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
