#!/usr/bin/env bash
set -euo pipefail

project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
temp_root="${TMPDIR:-$project_root/.zig-cache}"
mkdir -p "$temp_root"
work_dir=$(mktemp -d "$temp_root/grpc-lite-typed-consumer.XXXXXX")
trap 'rm -rf "$work_dir"' EXIT
archive="$work_dir/grpc-lite.tar.gz"
consumer="$work_dir/consumer"
global_cache="$work_dir/global-cache"
mkdir -p "$consumer/src" "$consumer/proto" "$global_cache/p"

source "$project_root/tests/consumer/zig_common.sh"
prepare_package
prefetch_native_packages
prefetch_package zio
prefetch_package protobuf
prefetch_package grpc_proto

# Normally leave protoc uncached to exercise lazy dependency resolution. An
# explicit local archive supports environments where Zig's HTTP fetch fails.
if [[ ${GRPC_LITE_SYSTEM_PROTOC:-0} != 1 && ( -n "${GRPC_LITE_PROTOC_ARCHIVE:-}" || -n "${GRPC_LITE_DEPENDENCY_CACHE:-}" ) ]]; then
    case $(uname -m) in
        x86_64) protoc_arch=x86_64 ;;
        aarch64|arm64) protoc_arch=aarch_64 ;;
        *) printf 'unsupported protoc host architecture: %s\n' "$(uname -m)" >&2; exit 1 ;;
    esac
    protoc_hash=$(package_pin "protoc-linux-$protoc_arch" hash protobuf)
    if [[ -n "${GRPC_LITE_DEPENDENCY_CACHE:-}" ]]; then
        prefetch_prepared_package "$protoc_hash"
    else
        actual_hash=$(ZIG_GLOBAL_CACHE_DIR="$global_cache" zig fetch "$GRPC_LITE_PROTOC_ARCHIVE")
        if [[ "$actual_hash" != "$protoc_hash" ]]; then
            printf 'protoc package hash mismatch: expected %s, got %s\n' "$protoc_hash" "$actual_hash" >&2
            exit 1
        fi
    fi
fi

# Compile the tutorial's actual build file, rather than a second copy that can
# drift. Inputs come from the source snapshot; no generated code is copied.
python3 - "$package_source" "$consumer" <<'PY'
from pathlib import Path
import re
import shutil
import sys

package, consumer = map(Path, sys.argv[1:])
blocks = re.findall(r"```zig\n(.*?)\n```", (package / "docs/zig/task-based.md").read_text(), re.S)
builds = [block for block in blocks if 'const grpc_build = @import("grpc_lite");' in block]
if len(builds) != 1:
    raise SystemExit("expected exactly one standalone build.zig in docs/zig/task-based.md")
(consumer / "build.zig").write_text(builds[0] + "\n")
shutil.copy2(package / "examples/zio_typed.zig", consumer / "src/main.zig")
shutil.copy2(package / "proto/echo.proto", consumer / "proto/echo.proto")
PY
zio_url=$(package_pin zio url)
zio_hash=$(package_pin zio hash)
cat >"$consumer/build.zig.zon" <<EOF
.{
    .name = .grpc_lite_typed_consumer,
    .version = "0.0.0",
    .fingerprint = 0x4a65243371713683,
    .minimum_zig_version = "0.17.0",
    .dependencies = .{
        .grpc_lite = .{ .url = "$package_url", .hash = "$package_hash" },
        .zio = .{
            .url = "$zio_url",
            .hash = "$zio_hash",
        },
    },
    .paths = .{ "build.zig", "build.zig.zon", "src", "proto" },
}
EOF

optimizations=(Debug ReleaseSafe)
if [[ ${GRPC_LITE_CONSUMER_QUICK:-0} == 1 ]]; then
    optimizations=(Debug)
fi
for optimize in "${optimizations[@]}"; do
    ZIG_GLOBAL_CACHE_DIR="$global_cache" zig build --build-file "$consumer/build.zig" \
        -Doptimize="$optimize" --summary all
    /usr/bin/timeout --kill-after=2s 30s "$consumer/zig-out/bin/typed-task-echo"
    if [[ -n ${GRPC_LITE_EXPECTED_PROTO:-} ]]; then
        cmp "$GRPC_LITE_EXPECTED_PROTO" "$consumer/.zig-cache/echo-proto/demo.pb.zig"
    fi
done
printf '%s\n' 'PASS typed task package consumer: documented build, generated protobuf, unary and all streaming cardinalities'
