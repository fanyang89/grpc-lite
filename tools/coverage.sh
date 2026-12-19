#!/usr/bin/env bash
set -euo pipefail

project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
output_dir="$project_root/coverage"
test_binary="$project_root/zig-out/coverage/grpc-lite-tests"

if [[ -n "${KCOV_IMAGE:-}" ]]; then
    if ! command -v docker >/dev/null 2>&1; then
        echo "docker is required to run the configured kcov image" >&2
        exit 1
    fi
    kcov=(
        docker run --rm
        --security-opt seccomp=unconfined
        --user "$(id -u):$(id -g)"
        --volume "$project_root:$project_root"
        --workdir "$project_root"
        "$KCOV_IMAGE"
        /usr/local/bin/kcov
    )
else
    if ! command -v kcov >/dev/null 2>&1; then
        echo "kcov is required to generate coverage" >&2
        exit 1
    fi
    kcov=(kcov)
fi

rm -rf "$output_dir"
if [[ ${GRPC_LITE_BUILD_SYSTEM:-zig} == bazel ]]; then
    # Use Zig's glibc baseline even if the host is newer than the kcov image.
    bazel build --define=portable_glibc=true //:coverage_bin
    test_binary="$project_root/.zig-cache/coverage/grpc-lite-tests"
    install -Dm755 bazel-bin/coverage_bin "$test_binary"
    # The sandbox recorded in DWARF is gone by the time kcov runs.
    compiled_src=$(readelf --debug-dump=info "$test_binary" |
        awk '/DW_AT_comp_dir/ && /\/execroot\/_main\/src$/ && !found {print $NF; found=1}')
    if [[ -z $compiled_src ]]; then
        echo "Missing Bazel source directory in coverage debug info" >&2
        exit 1
    fi
    kcov+=("--replace-src-path=$compiled_src:$project_root/src")
else
    zig build coverage-bin
fi
"${kcov[@]}" \
    --include-path="$project_root/src" \
    --exclude-pattern="/.zig-cache/,/zig-pkg/,/third_party/" \
    "$output_dir" \
    "$test_binary"

reports=("$output_dir"/*/cobertura.xml)
if [[ ! -f "${reports[0]}" ]]; then
    echo "kcov did not produce a Cobertura report" >&2
    exit 1
fi

cp "${reports[0]}" "$output_dir/cobertura.xml"
if ! grep -Eq 'lines-valid="[1-9][0-9]*"' "$output_dir/cobertura.xml"; then
    echo "kcov produced an empty coverage report" >&2
    exit 1
fi
printf 'Coverage report: %s\n' "$output_dir/cobertura.xml"
