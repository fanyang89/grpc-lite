#!/usr/bin/env bash
set -euo pipefail

project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
temp_root="${TMPDIR:-$project_root/.zig-cache}"
mkdir -p "$temp_root"
work_dir=$(mktemp -d "$temp_root/grpc-lite-raw-consumer.XXXXXX")
trap 'rm -rf "$work_dir"' EXIT

archive="$work_dir/grpc-lite.tar.gz"
consumer="$work_dir/consumer"
global_cache="$work_dir/global-cache"
mkdir -p "$consumer/src" "$global_cache/p"

source "$project_root/tests/consumer/zig_common.sh"
prepare_package
prefetch_native_packages

cp "$package_source/tests/consumer/raw/build.zig" "$consumer/build.zig"
cp "$package_source/tests/consumer/raw/src/main.zig" "$consumer/src/main.zig"
cp "$package_source/tests/consumer/raw/src/gperftools.zig" "$consumer/src/gperftools.zig"
cat >"$consumer/build.zig.zon" <<EOF
.{
    .name = .grpc_lite_raw_consumer,
    .version = "0.0.0",
    .minimum_zig_version = "0.17.0",
    .fingerprint = 0x7b2e24f38b336dd0,
    .dependencies = .{
        .grpc_lite = .{
            .url = "$package_url",
            .hash = "$package_hash",
        },
    },
    .paths = .{ "build.zig", "build.zig.zon", "src" },
}
EOF

assert_unresolved() {
    local name path
    for name in "$@"; do
        path="$consumer/zig-pkg/$(package_pin "$name" hash)"
        if [[ -e "$path" || -L "$path" ]]; then
            printf 'raw consumer unexpectedly resolved %s\n' "$name" >&2
            exit 1
        fi
    done
}

ZIG_GLOBAL_CACHE_DIR="$global_cache" zig build --build-file "$consumer/build.zig" --summary all
/usr/bin/timeout --kill-after=2s 30s "$consumer/zig-out/bin/grpc-lite-raw-consumer"
assert_unresolved grpc_proto zio protobuf mbedtls gperftools
if [[ ${GRPC_LITE_CONSUMER_QUICK:-0} == 1 ]]; then
    echo 'PASS raw Debug package consumer'
    exit 0
fi
ZIG_GLOBAL_CACHE_DIR="$global_cache" zig build --build-file "$consumer/build.zig" \
    -Doptimize=ReleaseSafe --summary all
/usr/bin/timeout --kill-after=2s 30s "$consumer/zig-out/bin/grpc-lite-raw-consumer"
ZIG_GLOBAL_CACHE_DIR="$global_cache" zig build --build-file "$consumer/build.zig" \
    -Dtarget=x86_64-linux-gnu -Doptimize=ReleaseSafe \
    -Dsanitize-thread=true -Dsanitize-c=false --summary all
ZIG_GLOBAL_CACHE_DIR="$global_cache" zig build --build-file "$consumer/build.zig" \
    -Doptimize=Debug -Dsanitize-thread=false -Dsanitize-c=true --summary all
if ldd "$consumer/zig-out/bin/grpc-lite-raw-consumer" | grep -E 'lib(ssl|crypto)\.so' >/dev/null; then
    echo 'cleartext consumer unexpectedly links OpenSSL' >&2
    exit 1
fi
ZIG_GLOBAL_CACHE_DIR="$global_cache" zig build --build-file "$consumer/build.zig" \
    -Dtls=true --summary all
/usr/bin/timeout --kill-after=2s 30s "$consumer/zig-out/bin/grpc-lite-raw-consumer"
assert_unresolved mbedtls
prefetch_package mbedtls
ZIG_GLOBAL_CACHE_DIR="$global_cache" zig build --build-file "$consumer/build.zig" \
    -Dtls-backend=mbedtls --summary all
/usr/bin/timeout --kill-after=2s 30s "$consumer/zig-out/bin/grpc-lite-raw-consumer"
if ldd "$consumer/zig-out/bin/grpc-lite-raw-consumer" | grep -E 'lib(ssl|crypto)\.so' >/dev/null; then
    echo 'mbedTLS consumer unexpectedly links OpenSSL' >&2
    exit 1
fi
prefetch_package gperftools
ZIG_GLOBAL_CACHE_DIR="$global_cache" zig build --build-file "$consumer/build.zig" \
    -Doptimize=ReleaseFast -Dgperftools=true --summary all
"$consumer/zig-out/bin/grpc-lite-raw-consumer"

if find "$consumer/zig-pkg" -maxdepth 1 -name 'protobuf-*' -print -quit | grep -q .; then
    printf '%s\n' 'raw -Dprotobuf=false consumer unexpectedly resolved zig-protobuf' >&2
    exit 1
fi
assert_unresolved grpc_proto zio protobuf
