#!/usr/bin/env bash
set -euo pipefail
kind=$1
out=$2
source=$3
case "$kind" in
    unpack)
        mkdir -p "$ZIG_GLOBAL_CACHE_DIR"
        cp -RL "$5/." "$ZIG_GLOBAL_CACHE_DIR/"
        chmod -R u+w "$ZIG_GLOBAL_CACHE_DIR"
        mkdir -p "$out"
        tar xzf "$source" --strip-components=1 -C "$out"
        actual=$(zig fetch "$out")
        if [[ $actual != "$4" ]]; then
            echo "$source: expected Zig package $4, got $actual" >&2
            exit 1
        fi
        ;;
    plugin)
        zig build-exe --dep protobuf "-Mroot=$source/bootstrapped-generator/main.zig" \
            "-Mprotobuf=$source/src/protobuf.zig" -femit-bin="$out"
        ;;
    echo|interop)
        if [[ $kind == echo ]]; then
            include=$(dirname "$source")
            files=("$source")
        else
            include=$source
            files=("$source"/grpc/testing/{empty,messages,test}.proto)
        fi
        mkdir generated
        protoc --plugin=protoc-gen-zig="$PWD/$4" --zig_out=generated -I"$include" "${files[@]}"
        cp "generated/${out#*/bin/}" "$out"
        zig fmt "$out" >/dev/null
        ;;
    *) exit 2 ;;
esac
