#!/usr/bin/env bash
# Zig 0.17 builds its host helpers lazily. Seed only the compiler metadata
# and executable in private caches; never share writable caches or packages.
set -euo pipefail
kind=$1
out=$2
work=$(mktemp -d "$PWD/$(dirname "$out")/helper.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
export ZIG_GLOBAL_CACHE_DIR="$work/global" ZIG_LOCAL_CACHE_DIR="$work/local"
case "$kind" in
    maker)
        mkdir "$work/package"
        touch "$work/package/empty"
        zig fetch "$work/package" >/dev/null
        ;;
    translate-c)
        touch "$work/empty.h"
        zig translate-c -lc "$work/empty.h" >/dev/null
        ;;
    *) exit 2 ;;
esac
mkdir -p "$out/o"
cp -R "$work/global/"{b,h} "$out/"
for binary in "$work/global/o/"*/"$kind"; do
    test -x "$binary"
    dir="$out/o/$(basename "$(dirname "$binary")")"
    mkdir "$dir"
    cp "$binary" "$dir/"
done
