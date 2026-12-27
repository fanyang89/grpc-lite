#!/usr/bin/env bash
# Zig 0.17 builds the sanitizer and C++ runtimes lazily. Keep each action's
# compiler cache private, including when running without Bazel sandboxing.
set -euo pipefail
mode=$1
seed=$2
shift 2
work=$(mktemp -d "$PWD/tsan.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
export ZIG_GLOBAL_CACHE_DIR="$work/global" ZIG_LOCAL_CACHE_DIR="$work/local"
mkdir "$ZIG_GLOBAL_CACHE_DIR"

case "$mode" in
    prepare)
        target=$1
        optimize=$2
        flags=()
        if [[ $target != native ]]; then
            flags=(-target "$target")
        fi
        echo 'int main(void) { return 0; }' > "$work/probe.c"
        zig build-exe -lc "-O$optimize" -fsanitize-thread -fno-omit-frame-pointer \
            "${flags[@]}" "$work/probe.c" -femit-bin="$work/probe"
        # Collect final runtime outputs, not the individual objects already
        # packed into the archives. GNU links also need startup and libc stubs.
        seed=$(realpath -m "$seed")
        cd "$ZIG_GLOBAL_CACHE_DIR"
        test -s o/*/libtsan.a
        files=(b h o/*/*.a)
        if [[ $target != native ]]; then
            files+=(o/*/Scrt1.o o/*/*.so.*)
        fi
        tar --sort=name --mtime=@0 --owner=0 --group=0 -cf "$seed" "${files[@]}"
        ;;
    compile)
        tar -xf "$seed" -C "$ZIG_GLOBAL_CACHE_DIR"
        zig "$@"
        ;;
    *) exit 2 ;;
esac
