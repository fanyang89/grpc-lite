"""Inventory literal Zig project builds, including commands nested in scripts."""

from collections import Counter
from pathlib import Path
import re
import subprocess
import sys


# Counts are per invocation, not per line. Retire reference and fallback entries
# at the switch. Keep consumer checks independent of the repository builder.
GROUPS = {
    "reference": {
        "build/check_cache.py": 1,
        "mise.toml": 17,
        ".mise/tasks/check": 16,
        ".github/workflows/ci.yml": 10,
        ".github/workflows/dependencies.yml": 1,
    },
    "fallback": {
        ".mise/tasks/bench": 1,
        ".mise/tasks/bench-client": 1,
        ".mise/tasks/bench-server": 1,
        ".mise/tasks/build-gperftools": 1,
        ".mise/tasks/test-gperftools": 1,
        "scripts/interop.sh": 1,
        "tests/consumer/run_abi.sh": 1,
        "tests/consumer/run_cpp.sh": 2,
        "tests/official/run_http2.sh": 1,
        "tests/official/run_http2_edge.sh": 1,
        "tests/official/run_streaming_soak.sh": 1,
        "tests/official/run_tls.sh": 2,
        "tests/official/run_unary.sh": 3,
        "tools/coverage.sh": 1,
        "tools/transpile_c.sh": 1,
    },
    "consumer": {
        "tests/consumer/run_raw.sh": 7,
        "tests/consumer/run_typed_async.sh": 1,
        "build/check_checkout.sh": 5,
        "build/check_graph.sh": 1,
        "build/check_matrix.sh": 1,
    },
}
COMMAND = re.compile(
    r"""(?<![\w.-])(?:zig|\$\{?[Zz][Ii][Gg]\}?)["']?(?:\s+|\s*,\s*)["']?build(?![\w.-])"""
)


def inventory():
    files = (
        subprocess.check_output(["git", "ls-files", "-co", "--exclude-standard", "-z"])
        .decode()
        .split("\0")
    )
    counts = Counter()
    for name in sorted(set(files)):
        path = Path(name)
        if not name or name.startswith(("vendor/", "development/bazel-probe/")):
            continue
        if path.suffix == ".md" or path.is_symlink() or not path.is_file():
            continue
        data = path.read_bytes()
        if b"\0" in data:
            continue
        text = data.decode(errors="replace").replace("\\\n", "")
        matches = COMMAND.findall(text)
        if matches:
            counts[name] = len(matches)
        if name in GROUPS["fallback"] and "GRPC_LITE_BUILD_SYSTEM" not in text:
            raise SystemExit(f"{name}: missing Bazel selector")
    return counts


if __name__ == "__main__":
    expected = Counter()
    for group, files in GROUPS.items():
        expected.update(files)
        print(f"{group}: {sum(files.values())} calls in {len(files)} files")
    actual = inventory()
    if actual != expected:
        for name in sorted(actual.keys() | expected.keys()):
            if actual[name] != expected[name]:
                print(
                    f"{name}: expected {expected[name]}, found {actual[name]}",
                    file=sys.stderr,
                )
        raise SystemExit("Review changed callers and update the migration inventory")
