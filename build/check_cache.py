"""Measure C SDK rebuilds in disposable snapshots and assert Bazel action reuse."""

import argparse
from collections import Counter, defaultdict
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
NATIVE = {"//:cares", "//:nghttp2", "//:cpucycles"}
ZIG = {"//:grpc_static", "//:grpc_shared"}


def snapshot(dest):
    paths = (
        subprocess.check_output(
            ["git", "ls-files", "-co", "--exclude-standard", "-z"], cwd=ROOT
        )
        .decode()
        .split("\0")
    )
    for name in paths:
        if not name or not (ROOT / name).is_file():
            continue
        path = dest / name
        path.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / name, path, follow_symlinks=False)


def run(path, command, env):
    start = time.monotonic()
    result = subprocess.run(
        command,
        cwd=path,
        env=env,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    elapsed = time.monotonic() - start
    if result.returncode:
        raise SystemExit(result.stdout)
    return round(elapsed, 3)


def entries(log):
    # Bazel emits consecutive pretty-printed JSON objects, not JSON lines.
    decoder = json.JSONDecoder()
    text = log.read_text().strip()
    while text:
        entry, end = decoder.raw_decode(text)
        yield entry
        text = text[end:].lstrip()


def actions(log):
    for entry in entries(log):
        if entry["cacheHit"]:
            raise SystemExit("Unexpected shared cache hit; local measurement required")
        yield (
            entry["mnemonic"],
            entry["targetLabel"],
            float(entry["metrics"]["executionWallTime"].removesuffix("s")),
        )


def check_switches(work, env):
    # Use the checkout's disk cache setting, isolated by snapshot(). Revisit
    # each configuration after another has replaced its output paths.
    log = work / "execution.json"
    configs = (
        ("debug", []),
        ("safe", ["--config=safe"]),
        ("ubsan", ["--config=ubsan"]),
    )
    for revisit in (False, True):
        for name, flags in configs:
            elapsed = run(
                work / "src",
                [
                    "bazel",
                    f"--output_base={work}/base",
                    "test",
                    "--remote_cache=",
                    "--remote_executor=",
                    "--symlink_prefix=/",
                    "--lockfile_mode=error",
                    "--noshow_progress",
                    "--nocache_test_results",
                    f"--execution_log_json_file={log}",
                    *flags,
                    "//:raw_consumer",
                ],
                env,
            )
            records = list(entries(log))
            builds = [e for e in records if e["mnemonic"] != "TestRunner"]
            # Bazel also labels the XML report generator as TestRunner.
            tests = [
                e
                for e in records
                if e["mnemonic"] == "TestRunner"
                and "./raw_consumer" in e["commandArgs"]
            ]
            hits = [e for e in builds if e["runner"] == "disk cache hit"]
            compiled = [
                (e["mnemonic"], e["targetLabel"]) for e in builds if not e["cacheHit"]
            ]
            if len(tests) != 1 or tests[0]["cacheHit"]:
                raise SystemExit(f"{name}: expected one uncached test")
            if revisit:
                restored = {e["targetLabel"] for e in hits}
                if compiled or not NATIVE.union({"//:raw_consumer"}) <= restored:
                    raise SystemExit(
                        f"{name}: recompiled {compiled}, restored {restored}"
                    )
            elif ("GrpcZig", "//:raw_consumer") not in compiled:
                raise SystemExit(f"{name}: first build did not compile the consumer")
            phase = f"{name}-{'return' if revisit else 'first'}"
            yield (
                phase,
                dict(
                    seconds=elapsed,
                    disk_hits=len(hits),
                    compiled=compiled,
                    tests=len(tests),
                ),
            )


def build(work, phase, env, server):
    log = work / "execution.json"
    events = work / "events.json"
    elapsed = run(
        work / "src",
        [
            "bazel",
            *([] if server else ["--batch"]),
            f"--output_base={work}/base",
            "build",
            "--disk_cache=",
            "--remote_cache=",
            "--repo_contents_cache=",
            "--symlink_prefix=/",
            # The optional pin edit changes the extension digest in this snapshot.
            "--lockfile_mode=update"
            if phase == "optional"
            else "--lockfile_mode=error",
            "--noshow_progress",
            "--repo_env=GRPC_LITE_BAZEL_RAW_ONLY=1",
            f"--execution_log_json_file={log}",
            f"--build_event_json_file={events}",
            "//sdk:c",
        ],
        env,
    )
    with events.open() as stream:
        metrics = next(
            e["buildMetrics"] for e in map(json.loads, stream) if "buildMetrics" in e
        )
    stats = metrics["actionSummary"].get("actionCacheStatistics", {})
    timings = list(actions(log))
    executed = [(kind, label) for kind, label, _ in timings]
    native = [label for kind, label in executed if kind == "GrpcNative"]
    zig = [label for kind, label in executed if kind == "GrpcZig"]
    expected = {
        "cold": (NATIVE, ZIG),
        "unchanged": (set(), set()),
        "zig": (set(), ZIG),
        "native": ({"//:cpucycles"}, ZIG),
        "optional": (set(), set()),
    }[phase]
    if (sorted(native), sorted(zig)) != tuple(sorted(group) for group in expected):
        raise SystemExit(f"{phase}: unexpected native or Zig actions: {executed}")
    # A resident server can reuse Skyframe nodes without probing the disk cache.
    if phase in ("unchanged", "optional") and (
        executed or (not server and not stats.get("hits"))
    ):
        raise SystemExit(f"{phase}: expected full reuse, got {executed}, {stats}")
    translations = [label for kind, label in executed if kind == "GrpcTranslate"]
    if translations != (["//:cpucycles"] if phase == "cold" else []):
        raise SystemExit(
            f"{phase}: expected a separately cached cpucycles translation, got {translations}"
        )
    return dict(
        seconds=elapsed,
        cycles_seconds=sum(
            t for k, l, t in timings if k == "GrpcNative" and l == "//:cpucycles"
        ),
        translation_seconds=sum(t for k, _, t in timings if k == "GrpcTranslate"),
        hits=stats.get("hits", 0),
        misses=stats.get("misses", 0),
        spawns=Counter(kind for kind, _ in executed),
        native=sorted(native),
    )


def replace(path, old, new):
    text = path.read_text()
    if old not in text:
        raise SystemExit(f"Missing edit anchor {old} in {path}")
    path.write_text(text.replace(old, new))


def measure(work, reference, server, switches):
    src = work / "src"
    snapshot(src)
    cache = Path(
        os.environ.get("GRPC_LITE_DEPENDENCY_CACHE", ROOT / ".zig-cache/dependencies")
    ).resolve()
    env = dict(
        os.environ,
        GRPC_LITE_DEPENDENCY_CACHE=str(cache),
        ZIG_GLOBAL_CACHE_DIR=str(work / "zig-global"),
    )
    if switches:
        yield from check_switches(work, env)
        return
    if reference:
        shutil.copytree(
            cache / "p", work / "zig-global/p", ignore=shutil.ignore_patterns("*.tmp")
        )
    for phase in ("cold", "unchanged", "zig", "native", "optional"):
        if phase == "zig":
            root = src / "src/root.zig"
            root.write_text(
                "// Cache check: shift source line numbers.\n" + root.read_text()
            )
        elif phase == "native":
            for name in ("build/defs/native.bzl", "build.zig"):
                replace(src / name, '"-fwrapv"', '"-fwrapv", "-fno-omit-frame-pointer"')
        elif phase == "optional":
            # An invalid optional pin must never be resolved in a raw build.
            replace(
                src / "build/defs/sources.bzl", "mbedtls-3.6.6", "mbedtls-cache-probe"
            )
        row = build(work, phase, env, server)
        if reference and phase != "optional":
            row["reference_seconds"] = run(
                src,
                [
                    "zig",
                    "build",
                    "install-c-sdk",
                    "-Dprotobuf=false",
                    "-j4",
                ],
                env,
            )
        yield phase, row


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--rounds", type=int, default=3)
    parser.add_argument(
        "--switches",
        action="store_true",
        help="verify checkout disk cache and uncached tests across configurations",
    )
    parser.add_argument(
        "--server", action="store_true", help="reuse one Bazel server per round"
    )
    parser.add_argument(
        "--reference", action="store_true", help="also time the Zig checkout SDK"
    )
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    if args.switches:
        if args.reference:
            parser.error("--switches cannot be combined with --reference")
        args.server = True
    timings = defaultdict(list)
    (ROOT / ".zig-cache").mkdir(exist_ok=True)
    for index in range(args.rounds):
        with tempfile.TemporaryDirectory(dir=ROOT / ".zig-cache") as directory:
            work = Path(directory)
            try:
                for phase, row in measure(
                    work, args.reference, args.server, args.switches
                ):
                    print(
                        json.dumps(
                            dict(
                                round=index + 1, phase=phase, server=args.server, **row
                            )
                        ),
                        flush=True,
                    )
                    for key in (
                        "seconds",
                        "reference_seconds",
                        "hits",
                        "disk_hits",
                        "misses",
                        "cycles_seconds",
                        "translation_seconds",
                    ):
                        if key in row:
                            timings[phase, key].append(row[key])
            finally:
                if args.server and (work / "base/server").exists():
                    run(
                        work / "src",
                        ["bazel", f"--output_base={work}/base", "shutdown"],
                        os.environ,
                    )
    for phase in dict.fromkeys(name for name, _ in timings):
        print(
            json.dumps(
                dict(
                    median=phase,
                    **{
                        key: statistics.median(values)
                        for (name, key), values in timings.items()
                        if name == phase
                    },
                )
            )
        )
