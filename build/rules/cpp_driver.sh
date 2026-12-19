#!/usr/bin/env bash
set -euo pipefail

mode=$1
shift
if [[ $mode == generate ]]; then
    out=$1
    shift
    mkdir -p "$out"
    exec protoc "--grpc_lite_cpp_out=$out" "$@"
fi

work=$(mktemp -d "$PWD/cpp.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
export ZIG_LOCAL_CACHE_DIR="$work/local" ZIG_GLOBAL_CACHE_DIR="$work/global"

case "$mode" in
    plugin|plugin-c)
        protobuf=$1
        command=$2
        root=$3
        opt=$4
        shift 4
        # Keep the compiler schema and its relative import under one module root.
        mkdir -p "$work/google/protobuf"
        cp "$protobuf/bootstrapped-generator/google/protobuf.pb.zig" "$work/google/"
        cp "$protobuf/bootstrapped-generator/google/protobuf/compiler.pb.zig" "$work/google/protobuf/"
        cat >"$work/root.zig" <<'EOF'
const compiler = @import("google/protobuf/compiler.pb.zig");
pub const CodeGeneratorRequest = compiler.CodeGeneratorRequest;
pub const CodeGeneratorResponse = compiler.CodeGeneratorResponse;
EOF
        runner=()
        if [[ $command == test ]]; then
            set -- --test-no-exec "$@"
        elif [[ $mode == plugin-c ]]; then
            # Match the single-CPU release build to stabilize C emission order.
            runner=(taskset -c "$(python3 -c 'import os; print(min(os.sched_getaffinity(0)))')")
        fi
        "${runner[@]}" zig "$command" "$@" "$opt" --dep protobuf --dep protobuf_plugin "-Mroot=$root" \
            "$opt" --dep protobuf "-Mprotobuf_plugin=$work/root.zig" \
            "$opt" "-Mprotobuf=$protobuf/src/protobuf.zig"
        ;;
    compile)
        zig "$@"
        ;;
    *)
        echo "Unknown C++ build action: $mode" >&2
        exit 1
        ;;
esac
