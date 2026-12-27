#!/usr/bin/env bash
set -euo pipefail

export LC_ALL=C
export TZ=UTC
umask 022

project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$project_root/tools/transpiled_c_target.sh"
if [[ ${1:-} == --assemble && $# == 8 ]]; then
    # Internal Bazel action: no checkout, Git or tracked Zig entry points.
    build_system=assemble
    output_dir=$2
    runtime=$3
    plugin=$4
    status_file=$5
    version=$6
    required_zig=$7
    [[ $transpiled_c_target == "$8" ]] || exit 2
elif [[ $# -gt 1 ]]; then
    printf 'usage: %s [output-directory]\n' "$0" >&2
    exit 2
else
    output_dir=${1:-"$project_root/transpiled"}
    build_system=${GRPC_LITE_BUILD_SYSTEM:-zig}
    case "$build_system" in
        bazel)
            case "$(uname -m)" in
                amd64|x86_64) host_arch=x86_64 ;;
                arm64|aarch64) host_arch=aarch64 ;;
                *) echo 'Unsupported Bazel host architecture' >&2; exit 2 ;;
            esac
            if [[ $transpiled_c_target != "$host_arch-linux-gnu" ]]; then
                echo 'Bazel transpilation requires a matching host architecture' >&2
                exit 2
            fi
            startup=()
            options=()
            prefix="$project_root/bazel-"
            if [[ -n ${GRPC_LITE_BAZEL_OUTPUT_BASE:-} ]]; then
                base=$(realpath -m "$GRPC_LITE_BAZEL_OUTPUT_BASE")
                startup=(--batch "--output_base=$base")
                options=(--disk_cache= --remote_cache= --remote_executor= --noremote_accept_cached)
                prefix="$base/links-"
            fi
            (
                cd "$project_root"
                # translate-c must see the same CPU features on every host core.
                bazel "${startup[@]}" build --workspace_status_command=build/rules/dist_status.sh \
                    --define=portable_glibc=true "${options[@]}" --symlink_prefix="$prefix" //dist:transpiled_c
            )
            tree="${prefix}bin/dist/transpiled_c"
            if [[ ! "$tree" -ef "$output_dir" ]]; then
                rm -rf "$output_dir"
                # Bazel tree artifacts can have read-only directories.
                install -Dm644 "$tree/manifest.json" "$output_dir/manifest.json"
                install -Dm644 "$tree/include/zig.h" "$output_dir/include/zig.h"
                install -Dm644 -t "$output_dir/src" "$tree/src/"*.c
            fi
            exit 0
            ;;
        zig)
            version=$(sed -n 's/^[[:space:]]*\.version = "\([^"]*\)",$/\1/p' "$project_root/build.zig.zon")
            required_zig=$(sed -n 's/^[[:space:]]*\.minimum_zig_version = "\([^"]*\)",$/\1/p' "$project_root/build.zig.zon")
            ;;
        *) printf 'Unsupported GRPC_LITE_BUILD_SYSTEM: %s\n' "$build_system" >&2; exit 2 ;;
    esac
fi

if [[ -z "$version" || -z "$required_zig" ]]; then
    printf '%s\n' 'Could not read project or Zig version' >&2
    exit 1
fi
actual_zig=$(zig version)
if [[ "$actual_zig" != "$required_zig" ]]; then
    printf 'Zig version mismatch: expected %s, got %s\n' "$required_zig" "$actual_zig" >&2
    exit 1
fi

build_zig() {
    for command_name in python3 taskset; do
        if ! command -v "$command_name" >/dev/null 2>&1; then
            printf 'Required command not found: %s\n' "$command_name" >&2
            exit 1
        fi
    done
    selected_cpu=$(python3 - <<'PY'
import os
import sys

try:
    allowed_cpus = os.sched_getaffinity(0)
except (AttributeError, OSError) as error:
    print(f"Could not query CPU affinity: {error}", file=sys.stderr)
    raise SystemExit(1)
if not allowed_cpus:
    print("Could not select a CPU: affinity set is empty", file=sys.stderr)
    raise SystemExit(1)
print(min(allowed_cpus))
PY
    )

    cache_dir=${GRPC_LITE_ZIG_CACHE_DIR:-"$project_root/.zig-cache/transpile-c"}
    global_cache_dir=${GRPC_LITE_ZIG_GLOBAL_CACHE_DIR:-"$project_root/.zig-cache/transpile-c-global"}
    rm -rf "$output_dir" "$cache_dir"
    mkdir -p "$output_dir" "$cache_dir" "$global_cache_dir"
    if [[ -n "${GRPC_LITE_DEPENDENCY_CACHE:-}" ]]; then
        mkdir -p "$global_cache_dir/p"
        if [[ ! "$GRPC_LITE_DEPENDENCY_CACHE/p" -ef "$global_cache_dir/p" ]]; then
            cp "$GRPC_LITE_DEPENDENCY_CACHE"/p/*.tar.gz "$global_cache_dir/p/"
        fi
    fi
    (
        cd "$project_root"
        ZIG_GLOBAL_CACHE_DIR="$global_cache_dir" taskset -c "$selected_cpu" zig build transpile-c -j1 \
            -Dtarget="$transpiled_c_target" \
            -Dtranspile-c=true \
            -Dprotobuf=true \
            -Doptimize=ReleaseSafe \
            --cache-dir "$cache_dir" \
            --prefix "$output_dir" \
            --summary all
    )
}

if [[ $build_system == assemble ]]; then
    commit=$(sed -n 's/^STABLE_GRPC_LITE_COMMIT //p' "$status_file")
    dirty=$(sed -n 's/^STABLE_GRPC_LITE_DIRTY //p' "$status_file")
    if [[ ! $commit =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ || ! $dirty =~ ^(true|false)$ ]]; then
        echo 'Invalid Git provenance: build with --workspace_status_command=build/rules/dist_status.sh' >&2
        exit 1
    fi
    zig_lib=$(zig env | sed -n 's/^[[:space:]]*\.lib_dir = "\(.*\)",$/\1/p')
    test -n "$zig_lib"
    install -Dm644 "$zig_lib/zig.h" "$output_dir/include/zig.h"
    install -Dm644 "$runtime" "$output_dir/src/grpc_lite.c"
    install -Dm644 "$plugin" "$output_dir/src/protoc-gen-grpc_lite_cpp.c"
else
    build_zig
    commit=$(git -C "$project_root" rev-parse HEAD)
    changes=$(git -C "$project_root" status --porcelain)
    dirty=false
    if [[ -n "$changes" ]]; then
        dirty=true
    fi
fi

# Zig's x86 clone assembly uses LLVM-style comments, which GNU as rejects.
# AArch64 uses // comments natively; rewriting them would break its assembly.
if [[ "$transpiled_c_target" == x86_64-linux-gnu ]]; then
    perl -pi -e 's{// SYS_}{# SYS_}g' "$output_dir/src/protoc-gen-grpc_lite_cpp.c"
fi

# Zig 0.16 emits unstable numeric suffixes for these otherwise identical tuple
# types. Canonicalize the C identifiers so clean transpilation is reproducible.
perl -pi -e 's{\b(tuple_2_[A-Za-z0-9_]*_u1)_\d+\b}{${1}_0}g' "$output_dir/src/"*.c

cat >"$output_dir/manifest.json" <<EOF
{
  "schema_version": 1,
  "project_version": "$version",
  "source_commit": "$commit",
  "dirty": $dirty,
  "zig_version": "$actual_zig",
  "target": "$transpiled_c_target",
  "optimization": "ReleaseSafe",
  "tls": false
}
EOF

expected_files=$'include/zig.h\nmanifest.json\nsrc/grpc_lite.c\nsrc/protoc-gen-grpc_lite_cpp.c'
actual_files=$(cd "$output_dir" && find . -type f -print | sed 's|^\./||' | LC_ALL=C sort)
if [[ "$actual_files" != "$expected_files" ]]; then
    printf 'Unexpected transpiled C output in %s:\n%s\n' "$output_dir" "$actual_files" >&2
    exit 1
fi
