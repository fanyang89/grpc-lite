#!/usr/bin/env bash
# Compare the export with the pre-migration build logic on the same sources.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .zig-cache
work=$(mktemp -d "$PWD/.zig-cache/checkout-parity.XXXXXX")
trap 'rm -rf "$work"' EXIT
export ZIG_GLOBAL_CACHE_DIR="${ZIG_GLOBAL_CACHE_DIR:-$PWD/.zig-cache/dependencies}"
mkdir "$work/export"
tar xf "${GRPC_LITE_ZIG_ARCHIVE:?set GRPC_LITE_ZIG_ARCHIVE to the exported archive}" -C "$work/export"
cmp build.zig.zon "$work/export/build.zig.zon"
cp -R "$work/export" "$work/baseline"
git show 5855b9f82433f2ae8f09bcddd039ee69e46fbb17:build.zig > "$work/baseline/build.zig"

# A sibling path dependency must work without a package URL or a Bazel workspace.
mkdir "$work/consumer"
cp -R "$work/export/tests/consumer/raw/"{build.zig,src} "$work/consumer/"
cat > "$work/consumer/build.zig.zon" <<'ZON'
.{
    .name = .grpc_lite_raw_consumer,
    .version = "0.0.0",
    .fingerprint = 0x7b2e24f38b336dd0,
    .dependencies = .{ .grpc_lite = .{ .path = "../export" } },
    .paths = .{ "build.zig", "build.zig.zon", "src" },
}
ZON
(
    cd "$work/consumer"
    zig build
    /usr/bin/timeout --kill-after=2s 30s zig-out/bin/grpc-lite-raw-consumer
)

interface() {
    (cd "$1" && zig build "$2" --help) |
        awk '/^Steps:/{steps=1; next} /^Project-Specific/{steps=0}
             (steps && NF) || /^  -D/{print $1}' | LC_ALL=C sort
}
for option in -Dprotobuf=false -Dprotobuf=true -Dzio=true -Dtranspile-c=true; do
    interface "$work/baseline" "$option" > "$work/reference.steps"
    interface "$work/export" "$option" > "$work/export.steps"
    grep -qx install "$work/reference.steps"
    diff -u "$work/reference.steps" "$work/export.steps"
    echo "PASS: steps and options $option"
done

inventory() {
    find "$1" ! -type d -printf '%P %y %l\n' | LC_ALL=C sort
}
steps=(install coverage-bin install-cpp-interop-protos install-cpp-e2e-server -Dzio=true)
(cd "$work/baseline" && zig build "${steps[@]}" --prefix "$work/reference")
(
    cd "$work/export"
    zig build "${steps[@]}" test test-async --prefix "$work/result" --summary all
    zig build transpile-c -Dtranspile-c=true -Doptimize=ReleaseSafe --prefix "$work/c"
)
inventory "$work/reference" > "$work/reference.files"
inventory "$work/result" > "$work/export.files"
diff -u "$work/reference.files" "$work/export.files"
for dir in include lib/cmake share; do
    diff -qr "$work/reference/$dir" "$work/result/$dir"
done
for file in include/zig.h src/grpc_lite.c src/protoc-gen-grpc_lite_cpp.c; do
    test -s "$work/c/$file"
done
echo "PASS: checkout install inventory, SDK headers, CMake files, schemas and C outputs"
