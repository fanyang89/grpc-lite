#!/usr/bin/env bash
# Exercise the production rules without either tracked Zig entry point.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
export GRPC_LITE_DEPENDENCY_CACHE=${GRPC_LITE_DEPENDENCY_CACHE:-"$root/.zig-cache/dependencies"}
temp_root=${TMPDIR:-"${XDG_CACHE_HOME:-$HOME/.cache}/grpc-lite"}
mkdir -p "$temp_root"
work=$(mktemp -d "$temp_root/graph.XXXXXXXX")
cleanup() {
    find "$work" -type d ! -perm -u+w -exec chmod u+w {} +
    rm -rf "$work"
}
trap cleanup EXIT
mkdir "$work/src"
git ls-files -co --exclude-standard -z -- . ':!build.zig' ':!build.zig.zon' |
    tar --null --no-recursion -cf - -T - |
    tar -xf - -C "$work/src"
cd "$work/src"
python3 - <<'PY'
from pathlib import Path

path = Path("build/defs/modules.bzl")
before = path.read_text()
after = before.replace('"src/root.zig"', '"src/graph_probe.zig"')
assert before != after
path.write_text(after)
Path("src/root.zig").rename("src/graph_probe.zig")
PY
bazel --batch --output_base="$work/output" test --repo_env=GRPC_LITE_BAZEL_RAW_ONLY=1 \
    //:raw_consumer //export:check
grep -F '"src/graph_probe.zig"' bazel-bin/zig_export/build.zig
test ! -e build.zig
test ! -e build.zig.zon
echo 'PASS: one module root change reached the direct compiler and Zig export'

# Both adapters must reject conflicting instrumentation before compilation.
mkdir "$work/export"
tar xf bazel-bin/zig_export/grpc-lite-*.tar.gz -C "$work/export"
conflict() {
    local bazel_flag=$1 zig_flag=$2 diagnostic=$3
    if bazel --batch --output_base="$work/output" build --nobuild \
        --define=tsan=true "--define=$bazel_flag=true" //:core_test >"$work/bazel.log" 2>&1; then
        echo "Bazel accepted TSan with $bazel_flag" >&2
        exit 1
    fi
    grep -m1 -F "$diagnostic" "$work/bazel.log"
    if (cd "$work/export" && zig build -Dprotobuf=false -Dsanitize-thread=true \
        "-D$zig_flag=true") >"$work/zig.log" 2>&1; then
        echo "Zig accepted TSan with $zig_flag" >&2
        exit 1
    fi
    grep -m1 -F "$diagnostic" "$work/zig.log"
}
conflict tcmalloc tcmalloc 'tcmalloc is incompatible with ThreadSanitizer'
conflict ubsan sanitize-c 'ThreadSanitizer and UndefinedBehaviorSanitizer are mutually exclusive'
