#!/usr/bin/env bash
# Called from run.sh in the isolated Bazel workspace.
set -euo pipefail
root=$1
work=$2
tools=$3

build() {
    local forbid=$1
    shift
    bazel --ignore_all_rc_files --output_base="$work/output" --batch build \
        --action_env=PATH="$tools" --distdir="$work/dist" --spawn_strategy=sandboxed \
        --jobs=3 --repo_env=PROBE_FORBID_OPTIONAL="$forbid" //:pins //:grpc_source "$@"
}

# Make only verified source trees available to Zig. --system disables
# downloads; the typed consumer explicitly selects the host protoc.
prepare() {
    local name expected actual
    for name in "$@"; do
        expected=$(awk -v dep="$name" '$1 == dep {print $2}' bazel-bin/pins.txt)
        mkdir "$work/$name"
        tar xzf "bazel-bin/$name.tar.gz" --strip-components=1 -C "$work/$name"
        actual=$(zig fetch "$work/$name")
        if [[ $actual != "$expected" ]]; then
            echo "$name: expected $expected, got $actual" >&2
            exit 1
        fi
        mv "$work/$name" "$work/packages/$actual"
    done
}

consume() (
    cd "$work/$1"
    export PATH="$tools"
    if command -v bazel; then exit 1; fi
    cp -r "$work/packages" zig-pkg
    zig build --system zig-pkg -j4 --summary failures "${@:3}"
    timeout 30 "./zig-out/bin/$2"
)

mkdir -p "$work"/{packages,typed/src,typed/proto}
build 1 //:grpc_raw //:cares_archive //:nghttp2_archive //:cpucycles_archive //:nanozlog_archive //:zeit_archive
timeout 30 bazel-bin/grpc_raw.bin
prepare cares nghttp2 cpucycles nanozlog zeit
cp bazel-bin/grpc-lite.tar.gz "$work/package.tar.gz"
tar xf "$work/package.tar.gz" --strip-components=1 -C "$work/package"
package_hash=$(zig fetch "$work/package")
mkdir "$work/packages/$package_hash"
tar xf "$ZIG_GLOBAL_CACHE_DIR/p/$package_hash.tar.gz" --strip-components=1 -C "$work/packages/$package_hash"
cp -r "$root/tests/consumer/raw" "$work/raw"
cat > "$work/raw/build.zig.zon" <<EOF
.{
    .name = .grpc_lite_raw_consumer,
    .version = "0.0.0",
    .fingerprint = 0x7b2e24f38b336dd0,
    .dependencies = .{ .grpc_lite = .{ .url = "file://$work/package.tar.gz", .hash = "$package_hash" } },
    .paths = .{""},
}
EOF
consume raw grpc-lite-raw-consumer
echo 'PASS: native and exported raw RPCs without protobuf or zio'

build 0 //:grpc_typed //:protobuf_archive //:zio_archive //:echo_codegen
cmp bazel-bin/grpc-lite.tar.gz "$work/package.tar.gz"
timeout 30 bazel-bin/grpc_typed.bin
prepare protobuf zio
cp examples/zio_typed.zig "$work/typed/src/main.zig"
cp proto/echo.proto "$work/typed/proto/"
python3 - "$root/docs/zig/task-based.md" "$work/typed/build.zig" <<'PY'
from pathlib import Path
import re, sys

blocks = re.findall(r"```zig\n(.*?)\n```", Path(sys.argv[1]).read_text(), re.S)
build, = [b for b in blocks if 'const grpc_build = @import("grpc_lite");' in b]
Path(sys.argv[2]).write_text(build + "\n")
PY
zio_hash=$(awk '$1 == "zio" {print $2}' bazel-bin/pins.txt)
cat > "$work/typed/build.zig.zon" <<EOF
.{
    .name = .grpc_lite_typed_consumer,
    .version = "0.0.0",
    .fingerprint = 0x4a65243371713683,
    .dependencies = .{
        .grpc_lite = .{ .url = "file://$work/package.tar.gz", .hash = "$package_hash" },
        .zio = .{ .url = "file://$PWD/bazel-bin/zio.tar.gz", .hash = "$zio_hash" },
    },
    .paths = .{""},
}
EOF
consume typed typed-task-echo -fsys=protoc
cmp bazel-bin/demo.pb.zig "$work/typed/.zig-cache/echo-proto/demo.pb.zig"
echo 'PASS: native and exported typed RPCs with identical generated sources'
