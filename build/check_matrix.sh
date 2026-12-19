#!/usr/bin/env bash
# Test the rendered checkout outside the Bazel workspace, with its own package tree.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .zig-cache
work=$(mktemp -d "$PWD/.zig-cache/export-matrix.XXXXXX")
trap 'rm -rf "$work"' EXIT
export ZIG_GLOBAL_CACHE_DIR="${ZIG_GLOBAL_CACHE_DIR:-$PWD/.zig-cache/dependencies}"
tar xf "${GRPC_LITE_ZIG_ARCHIVE:?set GRPC_LITE_ZIG_ARCHIVE}" -C "$work"
cd "$work"
export TSAN_OPTIONS="halt_on_error=1:exitcode=66:suppressions=$PWD/tools/tsan.supp"
export UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1

check() {
    echo "=== $*"
    zig build test "$@" --summary all --test-timeout 30s -j"${GRPC_LITE_MATRIX_JOBS:-4}"
}
instrument() {
    check "$@" -Dsanitize-thread=false -Dsanitize-c=true
    if [[ $(uname -m) == x86_64 ]]; then
        # The reference zio TSan job selects GNU explicitly. TLS jobs use
        # the native target so OpenSSL headers match the host libraries.
        local target=()
        if [[ $1 == -Dzio=true ]]; then target=(-Dtarget=x86_64-linux-gnu); fi
        check "$@" "${target[@]}" -Doptimize=ReleaseSafe \
            -Dsanitize-thread=true -Dsanitize-c=false
    fi
}
case ${1:?expected runtime, allocator, openssl or mbedtls} in
    runtime)
        check -Dzio=true -Doptimize=ReleaseSafe
        check -Dio_uring=false -Dzio=true
        check -Dio_uring -Dprotobuf=false
        instrument -Dzio=true
        ;;
    allocator)
        check -Dgperftools=true
        check -Dgperftools=true -Dtcmalloc=false
        check -Dgperftools=false -Dtcmalloc=true
        ;;
    openssl|mbedtls)
        check -Dtls-backend="$1"
        check -Dtls-backend="$1" -Doptimize=ReleaseSafe
        instrument -Dtls-backend="$1"
        ;;
    *) echo "Unknown matrix group: $1" >&2; exit 2 ;;
esac
