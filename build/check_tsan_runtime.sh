#!/usr/bin/env bash
# A disk hit for a test binary can leave intermediate inputs unmaterialized.
# Request the seed and binaries explicitly before checking the private cache.
set -euo pipefail
case ${1:?expected clear, openssl or mbedtls} in
    clear)
        # Match ARCH in build/rules/repositories.bzl.
        arch=$(uname -m)
        case "$arch" in
            amd64|x86_64) target=x86_64-linux-gnu ;;
            arm64|aarch64) target=aarch64-linux-gnu ;;
            *) echo "Unsupported architecture: $arch" >&2; exit 2 ;;
        esac
        config=()
        ;;
    openssl|mbedtls) target=native; config=("--config=$1") ;;
    *) exit 2 ;;
esac
bazel build "${config[@]}" --config=tsan //:tsan_runtime \
    //:core_test //:raw_consumer //:c-api-smoke //:cpp-c-api-smoke
mkdir -p .zig-cache
work=$(mktemp -d "$PWD/.zig-cache/tsan-check.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
export ZIG_GLOBAL_CACHE_DIR="$work/global" ZIG_LOCAL_CACHE_DIR="$work/local"
mkdir "$ZIG_GLOBAL_CACHE_DIR"
tar -xf bazel-bin/tsan_runtime.tar -C "$ZIG_GLOBAL_CACHE_DIR"
flags=()
if [[ $target != native ]]; then
    flags=(-target "$target")
fi
echo 'int main(void) { return 0; }' > "$work/check.c"
zig build-exe -lc -Osafe -fsanitize-thread -fno-omit-frame-pointer \
    "${flags[@]}" "$work/check.c" -femit-bin="$work/check"
if [[ -n $(find "$ZIG_GLOBAL_CACHE_DIR/o" -name 'tsan*.o' -print -quit) ]]; then
    echo "Zig rebuilt the TSan runtime for $target" >&2
    exit 1
fi
for binary in core_test raw_consumer c-api-smoke cpp-c-api-smoke; do
    nm "bazel-bin/$binary" | grep ' T __tsan_init$' >/dev/null
done
echo "PASS: reused $target runtime and linked TSan into Zig, C and C++ tests"
