#!/usr/bin/env python3
"""Inventory lyric pairs, run the production alignment, and score recorded timing."""
import argparse
from collections import Counter, defaultdict
from contextlib import suppress
from dataclasses import dataclass
from difflib import SequenceMatcher
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import signal
import statistics
import subprocess
import tempfile
import time
import unicodedata

from legacy_compat import LEGACY_LRC_MARKER, environment as compatible_environment, profile

AUDIO_EXTENSIONS = ('mp3', 'flac', 'ncm', 'wma', 'ape', 'm4a', 'aac', 'wav', 'aiff', 'aif', 'caf')
LYRIC_EXTENSIONS = ('lrc', 'txt', 'srt', 'vtt', 'md', 'markdown')
PRODUCTION_TEST = 'SingYourWayUpCoreTests.TightVocalJoinTests/testTimedPairRunsTheProductionAlignment'
MAX_LYRIC_BYTES = 8 * 1024 * 1024
SIGNATURE = re.compile(rb'\[(?:singyourwayup|'+ re.escape(LEGACY_LRC_MARKER[1:-3]) + rb'):1:([0-9a-f]{64}):([0-9a-f]{64})\]')
TIME_MARKERS = re.compile(r'^(?:\[\d{1,4}:\d{2}(?:[.:]\d{1,3})?\]|<\d{1,4}:\d{2}(?:[.:]\d{1,3})?>)+')
TRAILING_TIME_MARKER = re.compile(r'<\d{1,4}:\d{2}(?:[.:]\d{1,3})?>$')
INSTRUMENTALS = {'instrumental', '纯音乐', '純音樂', '纯音乐请欣赏', '純音樂請欣賞',
                 '此歌曲为没有填词的纯音乐请您欣赏', '此歌曲為沒有填詞的純音樂請您欣賞',
                 'インストゥルメンタル', '연주곡'}


@dataclass
class Track:
    number: int
    audio: Path
    sha: str
    lyric: Path | None
    lyric_sha: str | None
    status: str
    signed: bool = False
    duplicate_of: int | None = None


def digest(path):
    state = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            state.update(block)
    return state.hexdigest()


def normalized(text):
    text = re.sub(r'《[^》]+》|〔([^｜]+)｜[^〕]+〕', lambda match: match[1] or '', text)
    return ''.join(c for c in unicodedata.normalize('NFKC', text).casefold() if c.isalnum())


def folded(text):
    return unicodedata.normalize('NFC', text).casefold()


def signature(data):
    if data.startswith(b'\xef\xbb\xbf'):
        data = data[3:]
    if not data.startswith((b'[singyourwayup:1:', LEGACY_LRC_MARKER)):
        return None, True
    header, _, body = data.partition(b'\n')
    match = SIGNATURE.fullmatch(header)
    if not match or match[2].decode() != hashlib.sha256(body).hexdigest():
        return None, False
    return match[1].decode(), True


def placeholder(data, extension):
    # Let the actual importer handle other encodings; this only recognizes explicit placeholders.
    encodings = ['utf-8-sig', 'gb18030', 'shift_jis', 'euc_kr']
    if data.startswith((b'\xff\xfe', b'\xfe\xff')):
        encodings.insert(0, 'utf-16')
    for encoding in encodings:
        try:
            text = data.decode(encoding)
        except UnicodeError:
            continue
        if not text.strip():
            return 'empty-lyrics'
        rows = []
        for row in text.splitlines():
            row = TRAILING_TIME_MARKER.sub('', TIME_MARKERS.sub('', row.strip())).strip()
            if not row or re.fullmatch(r'\[[a-zA-Z]+:[^\]]*\]', row):
                continue
            if extension in ('.srt', '.vtt') and (row == 'WEBVTT' or row.isdecimal() or
                    re.match(r'\d[\d:.]+[,.]\d+\s+-->', row)):
                continue
            rows.append(normalized(row))
        if not rows:
            return 'empty-lyrics'
        if all(row in INSTRUMENTALS for row in rows):
            return 'instrumental'
    return 'ready'


def inventory(root, recursive, extensions, lyric_extensions):
    files = root.rglob('*') if recursive else root.iterdir()
    paths = [path for path in files if path.is_file() and not path.is_symlink()]
    by_directory = defaultdict(lambda: defaultdict(list))
    for path in paths:
        if path.suffix.lower()[1:] in LYRIC_EXTENSIONS:
            by_directory[path.parent][folded(path.name)].append(path)
    audio = sorted((p for p in paths if p.suffix.lower()[1:] in extensions),
                   key=lambda p: (folded(p.relative_to(root).as_posix()), p.as_posix()))
    ready = defaultdict(list)
    tracks = []
    for number, path in enumerate(audio, 1):
        sha = digest(path)
        lyric = None
        status = 'missing-lyrics'
        for extension in lyric_extensions:
            candidates = by_directory[path.parent].get(folded(path.stem + '.' + extension), [])
            if not candidates:
                continue
            if len(candidates) == 1:
                lyric, = candidates
            else:
                status = 'ambiguous-lyrics'
            break
        track = Track(number, path, sha, lyric, None, status)
        tracks.append(track)
        if lyric is None:
            continue
        if lyric.stat().st_size > MAX_LYRIC_BYTES:
            track.status = 'oversize-lyrics'
            continue
        data = lyric.read_bytes()
        track.lyric_sha = hashlib.sha256(data).hexdigest()
        recording, intact = signature(data)
        track.signed = recording is not None
        if not intact:
            track.status = 'damaged-calibration'
        elif recording and recording != hashlib.sha256(sha.encode()).hexdigest():
            track.status = 'different-recording'
        else:
            track.status = placeholder(data, lyric.suffix.lower())
        if track.status == 'ready':
            ready[lyric].append(track)

    seen = {}
    for shared in ready.values():
        if len({track.sha for track in shared}) > 1:
            for track in shared:
                track.status = 'shared-lyrics-different-recordings'
            continue
        for track in shared:
            pair = track.sha, track.lyric_sha
            if pair in seen:
                track.status, track.duplicate_of = 'duplicate-pair', seen[pair]
            else:
                seen[pair] = track.number
    return tracks


def profile_songs(paths):
    profiles = set()
    for path in paths:
        profiles.update(path.rglob('Library.json') if path.is_dir() else [path])
    songs = defaultdict(list)
    for index, path in enumerate(sorted(profiles), 1):
        try:
            library = json.loads(path.read_text(encoding='utf-8'))
            for song in library['songs']:
                if song.get('analysis') is not None and song not in songs[song['id']]:
                    songs[song['id']].append(song)
        except (OSError, UnicodeError, ValueError, KeyError, TypeError, AttributeError) as error:
            raise ValueError(f'invalid profile #{index}') from error
    return songs


def numeric(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def span(row, duration):
    if not isinstance(row, dict):
        return None
    start, end = row.get('start'), row.get('end')
    if numeric(start) and numeric(end) and 0 <= start < end <= duration + .001:
        return start, end
    return None


def timing_truth(track, relative, truth_dir, duration):
    if truth_dir is None:
        return None
    path = truth_dir / relative.with_name(relative.name + '.json')
    if not path.is_file():
        return None
    try:
        truth = json.loads(path.read_text(encoding='utf-8'))
        if truth['audioSHA256'] != track.sha:
            raise ValueError('truth-recording-mismatch')
        if 'lyricSHA256' in truth and truth['lyricSHA256'] != track.lyric_sha:
            raise ValueError('truth-original-lyrics-mismatch')
        phrases = truth['phrases']
        if not isinstance(phrases, list) or not phrases:
            raise ValueError('invalid-truth')
        rows = []
        for row in phrases:
            time_span = span(row, duration)
            text = normalized(row['text'])
            line = row.get('line')
            if time_span is None or not text or (line is not None and
                    (type(line) is not int or line < 1)):
                raise ValueError('invalid-truth')
            if rows and (time_span[0] < rows[-1][1][0] or
                         (line is not None and rows[-1][2] is not None and line <= rows[-1][2])):
                raise ValueError('invalid-truth-order')
            rows.append((text, time_span, line))
        if any(row[2] is not None for row in rows) and any(row[2] is None for row in rows):
            raise ValueError('inconsistent-truth-line-indices')
        return rows
    except (OSError, UnicodeError, KeyError, TypeError, json.JSONDecodeError) as error:
        raise ValueError('invalid-truth') from error


def absolute_errors(values):
    if not values:
        return None
    ordered = sorted(map(abs, values))
    return {'mean': round(statistics.fmean(ordered), 4),
            'p95': round(ordered[math.ceil(.95 * len(ordered)) - 1], 4),
            'max': round(ordered[-1], 4)}


def truth_scores(phrases, spans, truth, args):
    current = [normalized(phrase['text']) for phrase in phrases]
    labels = [row[0] for row in truth]
    if truth[0][2] is None:
        matcher = SequenceMatcher(None, labels, current, autojunk=False)
        matches = [(a + i, b + i) for a, b, length in matcher.get_matching_blocks() for i in range(length)]
    else:
        matches = [(i, line - 1) for i, (text, _, line) in enumerate(truth)
                   if line <= len(current) and text == current[line - 1]]
    scored = [(a, b, spans[b][0] - truth[a][1][0], spans[b][1] - truth[a][1][1])
              for a, b in matches if spans[b] is not None]
    outliers = [(a + 1, b + 1) for a, b, start, end in scored
                if abs(start) > args.max_start_error + 1e-9 or abs(end) > args.max_end_error + 1e-9]
    first = next(((round(start, 4), round(end, 4)) for a, b, start, end in scored
                  if a == 0 and b == 0), None)
    result = {'expected': len(truth), 'textMatched': len(matches), 'timedMatched': len(scored),
              'unscoredReferenceLines': sorted(set(range(1, len(truth) + 1)) - {a + 1 for a, _, _, _ in scored}),
              'outsideTolerance': [reference for reference, _ in outliers],
              'outsideToleranceLines': [line for _, line in outliers], 'firstLineSignedStartEndError': first,
              'startAbsoluteError': absolute_errors([start for _, _, start, _ in scored]),
              'endAbsoluteError': absolute_errors([end for _, _, _, end in scored]),
              'boundaries': [{'line': b + 1, 'reference': truth[a][1], 'actual': spans[b],
                              'startError': round(start, 4), 'endError': round(end, 4)}
                             for a, b, start, end in scored]}
    failures = []
    if len(scored) / len(truth) < args.min_truth_coverage:
        failures.append('truth-coverage')
    if outliers:
        failures.append('boundary-error')
    if (truth[0][2] == 1 or (truth[0][2] is None and len(truth) == len(phrases))) and first is None:
        failures.append('first-line-missing')
    return result, failures


def evaluate(track, song, args):
    duration, phrases = song['duration'], song['phrases']
    if not numeric(duration) or duration <= 0 or not phrases:
        raise ValueError('empty-or-invalid-alignment')
    spans = [span(phrase.get('span'), duration) for phrase in phrases]
    playable = [(index, bound) for index, bound in enumerate(spans, 1) if bound is not None]
    overlaps = [(a, b) for (a, (_, left)), (b, (right, _)) in zip(playable, playable[1:])
                if left - right > .01000001]
    review = [index for index, phrase in enumerate(phrases, 1) if phrase['source'] == 'uncertain']
    low = [index for index, phrase in enumerate(phrases, 1)
           if phrase['source'] != 'manual' and numeric(phrase.get('confidence')) and
           phrase['confidence'] < args.low_confidence]
    invalid = [index for index, (phrase, bound) in enumerate(zip(phrases, spans), 1)
               if phrase.get('span') is not None and bound is None]
    unmarked = sorted(set(low + [index for index, bound in enumerate(spans, 1) if bound is None]) - set(review))
    coverage = len(playable) / len(phrases)
    result = {'phrases': len(phrases), 'timed': len(playable), 'timedCoverage': round(coverage, 4),
              'invalidSpanLines': invalid,
              'overlapLines': overlaps, 'reviewLines': review, 'lowConfidenceLines': low,
              'unmarkedLowConfidenceOrUntimedLines': unmarked,
              'firstPhraseSpan': spans[0], 'timingVersion': song['analysis'].get('timingVersion')}
    flags = [(invalid, 'invalid-span'), (overlaps, 'overlap'), (unmarked, 'unmarked-review'),
             (coverage < args.min_timed_coverage, 'timed-coverage')]
    failures = [name for value, name in flags if value]
    truth = timing_truth(track, track.audio.relative_to(args.audio_dir), args.truth_dir, duration)
    if truth is None:
        result['truth'] = None
        if args.require_truth:
            failures.append('missing-truth')
    else:
        result['truth'], truth_failures = truth_scores(phrases, spans, truth, args)
        failures.extend(truth_failures)
    return result, failures


def required_file(path, name, executable=False):
    if not path.is_file() or executable and not os.access(path, os.X_OK):
        raise ValueError(f'{name} is missing or unavailable')
    return str(path)


def runner_environment(args):
    helper = args.app / 'Contents/Helpers'
    overrides = {'SINGYOURWAYUP_WHISPER': required_file(
                     Path(compatible_environment().get('SINGYOURWAYUP_WHISPER', helper / 'whisper-cli')), 'Whisper', True),
                 'SINGYOURWAYUP_MODEL': required_file(args.model, 'Whisper model')}
    for variable, filename in (('SINGYOURWAYUP_NCMDUMP', 'ncmdump'), ('SINGYOURWAYUP_FFMPEG', 'ffmpeg')):
        candidate = helper / filename
        if variable not in compatible_environment() and candidate.is_file():
            overrides[variable] = str(candidate)
    environment = compatible_environment()
    environment.pop('SINGYOURWAYUP_VOCAL_MODEL', None)
    if args.vocal_model:
        if not args.vocal_model.is_dir():
            raise ValueError('compiled vocal model is missing')
        overrides['SINGYOURWAYUP_VOCAL_MODEL'] = str(args.vocal_model)
    environment.update(overrides)
    return environment


def stop_process(process):
    with suppress(ProcessLookupError):
        os.killpg(process.pid, signal.SIGTERM)
    with suppress(subprocess.TimeoutExpired):
        process.wait(timeout=3)
    with suppress(ProcessLookupError):
        os.killpg(process.pid, signal.SIGKILL)
    process.wait()


def run_production(track, job, args, environment):
    media, profile, temp = (job / name for name in ('media', 'profile', 'tmp'))
    for path in (media, profile, temp):
        path.mkdir(mode=0o700, parents=True)
    audio, lyric = (media / path.name for path in (track.audio, track.lyric))
    shutil.copyfile(track.audio, audio)
    shutil.copyfile(track.lyric, lyric)
    if digest(audio) != track.sha or digest(lyric) != track.lyric_sha:
        raise ValueError('inputs-changed-after-inventory')
    environment = dict(environment, SINGYOURWAYUP_DATA_DIR=str(profile), TMPDIR=str(temp),
                       SINGYOURWAYUP_QA_TIGHT_AUDIO=str(audio), SINGYOURWAYUP_QA_TIGHT_LYRIC=str(lyric))
    command = ['xcrun', 'xctest', '-XCTest', PRODUCTION_TEST, str(args.test_bundle)]
    with (job / 'xctest.log').open('w', encoding='utf-8') as log:
        process = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT, env=environment,
                                   start_new_session=True)
        try:
            status = process.wait(timeout=args.timeout)
        except (subprocess.TimeoutExpired, KeyboardInterrupt) as error:
            stop_process(process)
            if isinstance(error, KeyboardInterrupt):
                raise
            raise ValueError('production-timeout') from error
    if status != 0 or not any(line.startswith('PAIR ') for line in
                               (job / 'xctest.log').read_text(encoding='utf-8', errors='replace').splitlines()):
        raise ValueError('production-test-failed-or-skipped')
    candidates = profile_songs([profile / 'Library.json']).get(track.sha, [])
    if len(candidates) != 1:
        raise ValueError('production-recording-identity')
    saved = audio.with_suffix('.lrc').read_bytes()
    recording, intact = signature(saved)
    if not intact or recording != hashlib.sha256(track.sha.encode()).hexdigest():
        raise ValueError('incorrect-export-recording-signature')
    review = sum(phrase['source'] == 'uncertain' for phrase in candidates[0]['phrases'])
    if sum(row.startswith(b'[psreview:') for row in saved.splitlines()) != review:
        raise ValueError('export-review-count-mismatch')
    return candidates[0]


def within(path, root):
    if path.is_relative_to(root):
        return True
    return any(candidate.exists() and candidate.samefile(root) for candidate in (path, *path.parents))


def arguments():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', choices=('inventory', 'run', 'score'))
    parser.add_argument('--audio-dir', type=Path, required=True)
    parser.add_argument('--output', type=Path, default=Path('.build/lyrics-benchmark'))
    parser.add_argument('--recursive', action='store_true')
    parser.add_argument('--audio-extension', choices=AUDIO_EXTENSIONS, action='append')
    parser.add_argument('--lyric-extension', choices=LYRIC_EXTENSIONS)
    parser.add_argument('--show-files', action='store_true', help='include private relative paths and SHA-256')
    parser.add_argument('--truth-dir', type=Path)
    parser.add_argument('--require-truth', action='store_true')
    parser.add_argument('--profiles', type=Path, action='append', default=[])
    parser.add_argument('--test-bundle', type=Path)
    parser.add_argument('--app', type=Path, default=Path('.build/SingYourWayUp.app'))
    parser.add_argument('--model', type=Path, default=Path(compatible_environment().get(
        'SINGYOURWAYUP_MODEL', profile() / 'Models/ggml-small-q5_1.bin')))
    parser.add_argument('--vocal-model', type=Path)
    parser.add_argument('--keep-work', action='store_true', help='retain private copies, profiles and native logs')
    parser.add_argument('--timeout', type=int, default=970, help='maximum seconds per song')
    parser.add_argument('--max-start-error', type=float, default=.40)
    parser.add_argument('--max-end-error', type=float, default=.50)
    parser.add_argument('--min-timed-coverage', type=float, default=.90)
    parser.add_argument('--min-truth-coverage', type=float, default=.95)
    parser.add_argument('--low-confidence', type=float, default=.65)
    args = parser.parse_args()
    for key in ('audio_dir', 'output', 'truth_dir', 'test_bundle', 'app', 'model', 'vocal_model'):
        if getattr(args, key) is not None:
            setattr(args, key, getattr(args, key).expanduser().resolve())
    if not args.audio_dir.is_dir() or within(args.output, args.audio_dir):
        parser.error('provide an existing audio directory and a separate output directory')
    if args.truth_dir and (not args.truth_dir.is_dir() or within(args.output, args.truth_dir)):
        parser.error('provide an existing truth directory separate from the output directory')
    if args.require_truth and not args.truth_dir:
        parser.error('--require-truth requires --truth-dir')
    if args.mode == 'score' and (not args.profiles or not all(p.exists() for p in args.profiles)):
        parser.error('score requires one or more existing --profiles paths')
    if args.mode == 'run' and (not args.test_bundle or not args.test_bundle.is_dir() or not shutil.which('xcrun')):
        parser.error('run requires xcrun and a built --test-bundle')
    rates = (args.min_timed_coverage, args.min_truth_coverage, args.low_confidence)
    errors = (args.max_start_error, args.max_end_error)
    if any(not 0 <= rate <= 1 for rate in rates) or not all(numeric(x) and x >= 0 for x in errors) or args.timeout < 1:
        parser.error('rates must be from 0 to 1, error limits nonnegative, and timeout positive')
    return args


def main():
    args = arguments()
    tracks = inventory(args.audio_dir, args.recursive, args.audio_extension or AUDIO_EXTENSIONS,
                       [args.lyric_extension] if args.lyric_extension else LYRIC_EXTENSIONS)
    songs = profile_songs(args.profiles) if args.mode == 'score' else {}
    environment = runner_environment(args) if args.mode == 'run' and any(t.status == 'ready' for t in tracks) else None
    args.output.mkdir(parents=True, exist_ok=True)
    run_dir = Path(tempfile.mkdtemp(prefix='benchmark-', dir=args.output))
    results = []
    errors = {'ambiguous-lyrics', 'oversize-lyrics', 'different-recording',
              'damaged-calibration', 'shared-lyrics-different-recordings'}
    measured = 0
    for track in tracks:
        result = {'track': track.number, 'audioFormat': track.audio.suffix.lower()[1:],
                  'lyricFormat': track.lyric.suffix.lower()[1:] if track.lyric else None,
                  'status': track.status, 'signedSource': track.signed, 'duplicateOf': track.duplicate_of}
        if args.show_files:
            result.update(audio=track.audio.relative_to(args.audio_dir).as_posix(), audioSHA256=track.sha,
                          lyric=track.lyric.relative_to(args.audio_dir).as_posix() if track.lyric else None)
        if args.mode != 'inventory' and track.status == 'ready':
            start = time.monotonic()
            job = run_dir / f'track-{track.number:04d}'
            try:
                if args.mode == 'run':
                    song = run_production(track, job, args, environment)
                else:
                    candidates = songs.get(track.sha, [])
                    if len(candidates) != 1:
                        raise ValueError('ambiguous-profile' if candidates else 'missing-profile')
                    song, = candidates
                result['alignment'], failures = evaluate(track, song, args)
                result['status'] = 'failed' if failures else (
                    'passed' if result['alignment']['truth'] is not None else 'checked-without-truth')
                result['failures'] = failures
                measured += 1
            except (KeyError, TypeError, OSError):
                result.update(status='failed', failures=['invalid-profile-or-file-error'])
            except ValueError as error:
                result.update(status='failed', failures=[str(error)])
            finally:
                if args.mode == 'run' and not args.keep_work:
                    shutil.rmtree(job, ignore_errors=True)
            result['seconds'] = round(time.monotonic() - start, 2)
        results.append(result)
        print(f"{track.number:04d} {result['status']}", flush=True)
    counts = Counter(row['status'] for row in results)
    summary = {'mode': args.mode, 'counts': dict(counts), 'measured': measured, 'tracks': results,
               'criteria': {'startSeconds': args.max_start_error, 'endSeconds': args.max_end_error,
                            'minTimedCoverage': args.min_timed_coverage, 'minTruthCoverage': args.min_truth_coverage,
                            'lowConfidenceBelow': args.low_confidence, 'vocalModelRequested': bool(args.vocal_model)}}
    (run_dir / 'report.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(run_dir / 'report.json')
    return int(not tracks or (args.mode != 'inventory' and not measured) or
               any(counts[status] for status in errors | {'failed'}))


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (OSError, ValueError) as error:
        raise SystemExit(f'Benchmark unavailable: {error}') from None
