#!/usr/bin/env python3
"""Run one benchmark without competing with other local Whisper jobs."""

import fcntl
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

from legacy_compat import LEGACY_BENCHMARK_LOCK


def processes():
    listing = subprocess.check_output(
        ["/bin/ps", "-axww", "-o", "pid=,ppid=,comm="], text=True
    )
    table = {}
    for line in listing.splitlines():
        pid, parent, executable = line.split(None, 2)
        table[int(pid)] = (int(parent), Path(executable).name)
    return table


def process_tree(table, root):
    children = {}
    for pid, (parent, _) in table.items():
        children.setdefault(parent, []).append(pid)
    owned = [root]
    for parent in owned:
        owned.extend(children.get(parent, []))
    return set(owned)


def outside_whisper(table, owned=()):
    return any(name == "whisper-cli" and pid not in owned for pid, (_, name) in table.items())


def signal_process(pid, kind, group=False):
    try:
        (os.killpg if group else os.kill)(pid, kind)
    except ProcessLookupError:
        pass


def stop_benchmark(runner, owned):
    # The runner has its own session. Some native child launchers also create new process groups.
    signal_process(runner.pid, signal.SIGTERM, group=True)
    for pid in owned:
        signal_process(pid, signal.SIGTERM)
    try:
        runner.wait(timeout=2)
    except subprocess.TimeoutExpired:
        signal_process(runner.pid, signal.SIGKILL, group=True)
        runner.wait()
    active = processes()
    for pid in owned.intersection(active):
        signal_process(pid, signal.SIGKILL)


def run_benchmark(command):
    # Sample across the normal gap between launches of consecutive windows.
    for _ in range(5):
        if outside_whisper(processes()):
            print("Benchmark deferred while another Whisper process is active.", file=sys.stderr)
            return os.EX_TEMPFAIL
        time.sleep(0.25)

    runner = subprocess.Popen(command, start_new_session=True)
    owned = {runner.pid}
    try:
        while runner.poll() is None:
            table = processes()
            owned = process_tree(table, runner.pid)
            if outside_whisper(table, owned):
                print("Benchmark stopped after another Whisper process started.", file=sys.stderr)
                return os.EX_TEMPFAIL
            time.sleep(0.25)
        return runner.returncode if runner.returncode >= 0 else 128 - runner.returncode
    finally:
        if runner.poll() is None:
            stop_benchmark(runner, owned)


def main():
    command = sys.argv[1:]
    if command[:1] == ["--"]:
        command = command[1:]
    if not command:
        print("Usage: guard-whisper-benchmark.py -- command [args...]", file=sys.stderr)
        return os.EX_USAGE
    def stop_on_termination(_signal, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop_on_termination)
    lock = Path(tempfile.gettempdir()) / LEGACY_BENCHMARK_LOCK
    try:
        fd = os.open(lock, os.O_NOFOLLOW | os.O_CREAT | os.O_RDWR, 0o600)
        with os.fdopen(fd, "w") as file:
            try:
                fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                print("Another SingYourWayUp benchmark holds the local test lock.", file=sys.stderr)
                return os.EX_TEMPFAIL
            return run_benchmark(command)
    except (OSError, subprocess.SubprocessError, ValueError) as error:
        print(f"Benchmark guard could not verify a quiet inference environment. {error}", file=sys.stderr)
        return os.EX_TEMPFAIL
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
