"""Schedule independent verification jobs without sharing writable build trees."""

import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def capacity():
    """Budget four CPUs and four GiB of available memory per concurrent job."""
    try:
        cpus = len(os.sched_getaffinity(0))
        available = Path("/proc/meminfo").read_text().split("MemAvailable:")[1]
        memory = int(available.split()[0]) * 1024
        root = Path("/sys/fs/cgroup")
        for line in Path("/proc/self/cgroup").read_text().splitlines():
            if not line.startswith("0::"):
                continue
            group = root / line[3:].lstrip("/")
            for directory in (group, *group.parents):
                cpu = directory / "cpu.max"
                if cpu.exists():
                    quota, period = cpu.read_text().split()
                    if quota != "max":
                        cpus = min(cpus, int(quota) // int(period))
                limit = directory / "memory.max"
                if limit.exists() and (value := limit.read_text().strip()) != "max":
                    used = int((directory / "memory.current").read_text())
                    memory = min(memory, int(value) - used)
                if directory == root:
                    break
            return max(1, min(4, cpus // 4, memory // (4 << 30)))
    except (OSError, ValueError, IndexError, AttributeError):
        pass
    return 1


def terminate(children):
    def send(sig):
        for child in children:
            try:
                os.killpg(child.pid, sig)
            except ProcessLookupError:
                pass

    send(signal.SIGTERM)
    deadline = time.monotonic() + 10
    for child in children:
        try:
            child.wait(timeout=max(0, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            break
    # A group leader may have exited while its compiler is still running.
    send(signal.SIGKILL)
    for child in children:
        child.wait()


def schedule(jobs, slots, work):
    active = {}
    cancelled = 0

    def cancel(sig, _frame):
        nonlocal cancelled
        cancelled = sig

    handlers = {
        sig: signal.signal(sig, cancel)
        for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP)
    }
    try:
        while jobs or active:
            if cancelled:
                return 128 + cancelled
            for child, (name, start, log) in list(active.items()):
                status = child.poll()
                if status is None:
                    continue
                with log.open("rb") as source:
                    shutil.copyfileobj(source, sys.stdout.buffer)
                print(
                    f"[check] {name}: {time.monotonic() - start:.1f}s (exit {status})",
                    flush=True,
                )
                if status:
                    return status if status > 0 else 128 - status
                del active[child]
            while jobs and len(active) < slots and not cancelled:
                name, command, env = jobs.pop(0)
                log = work / f"{name}.log"
                print(f"[check] starting {name}: {log}", flush=True)
                with log.open("wb") as output:
                    child = subprocess.Popen(
                        command,
                        env={**os.environ, **env},
                        start_new_session=True,
                        stdout=output,
                        stderr=subprocess.STDOUT,
                    )
                active[child] = (name, time.monotonic(), log)
            if active:
                time.sleep(0.1)
        return 0
    finally:
        terminate(active)
        for sig, handler in handlers.items():
            signal.signal(sig, handler)


def main(archive):
    limit = os.environ.get("GRPC_LITE_CHECK_JOBS", "4")
    if limit not in ("1", "2", "3", "4"):
        raise SystemExit("GRPC_LITE_CHECK_JOBS must be 1, 2, 3 or 4")
    slots = min(int(limit), capacity())
    print(f"[check] concurrent jobs: {slots}", flush=True)
    with tempfile.TemporaryDirectory(dir=".zig-cache", prefix="check-") as tmp:
        work = Path(tmp).resolve()
        # Later configuration switches can repoint bazel-bin.
        snapshot = work / "source.tar.gz"
        shutil.copyfile(archive, snapshot)
        snapshot.chmod(0o444)
        consumer = {
            "GRPC_LITE_ZIG_ARCHIVE": str(snapshot),
            "GRPC_LITE_CONSUMER_QUICK": "0",
        }
        jobs = [
            ("raw-consumer", ["tests/consumer/run_raw.sh"], consumer),
            ("release", ["mise", "run", "test-consumer-cmake-c"], {}),
            ("typed-consumer", ["bash", "tests/consumer/run_typed_async.sh"], consumer),
            ("main", ["bash", "build/check_main.sh"], {}),
        ]
        return schedule(jobs, slots, work)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
