#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
mkdir -p "${TMPDIR:-$HOME/tmp}/opencode"
work=$(mktemp -d "${TMPDIR:-$HOME/tmp}/opencode/cares-export.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work"/{repo,package,dist}
cp "$here"/{BUILD.bazel,MODULE.bazel,*.bzl,*.in,compile.sh,*.zig} "$work/repo/"
cp -r "$root"/{src,vendor} "$work/repo/"
mkdir -p "$work/repo"/{examples,proto,tests/consumer/raw/src,tools}
cp "$root/tools/protobuf_codegen.zig" "$work/repo/tools/"
cp "$root/examples/zio_typed.zig" "$work/repo/examples/"
cp "$root/proto/echo.proto" "$work/repo/proto/"
cp "$root/tests/consumer/raw/src/main.zig" "$work/repo/tests/consumer/raw/src/"
cp -r "$here/consumer" "$work/"
cp "$here/main.zig" "$work/consumer/"
cd "$work/repo"
export ZIG_GLOBAL_CACHE_DIR="$work/global"
tools="$(dirname "$(command -v zig)")":"$(dirname "$(command -v cmake)")":"$(dirname "$(command -v ninja)")":/usr/bin:/bin
while read -r url hash; do
    cached="$here/../../.zig-cache/dependencies/$hash.tar.gz"
    if [[ -f "$cached" ]]; then
        cp "$cached" "$work/dist/${url##*/}"
    fi
done < <(awk -F'"' '/ url = / {url=$2} / zig_hash = / {print url, $2}' recipe.bzl)

if [[ ${1:-} == grpc ]]; then
    bash "$here/grpc.sh" "$root" "$work" "$tools"
    exit
fi

prepare() {
    local name=$1 hash actual
    hash=$(awk -F'"' "/\\.$name = / {print \$4}" bazel-bin/build.zig.zon)
    mkdir "$work/$name"
    tar xzf "bazel-bin/$name.tar.gz" --strip-components=1 -C "$work/$name"
    actual=$(zig fetch "$work/$name")
    if [[ "$actual" != "$hash" ]]; then
        echo "Zig package hash mismatch: expected $hash, got $actual" >&2
        exit 1
    fi
}

check() {
    local variant=$1 threads=$2 version=$3
    local forbid=1 tls=false
    local archives=(//:cares_archive)
    if [[ $variant == with_tls ]]; then
        forbid=0
        tls=true
        archives+=(//:mbedtls_archive)
    fi
    bazel --ignore_all_rc_files --output_base="$work/output" --batch build \
        --action_env=PATH="$tools" --distdir="$work/dist" --spawn_strategy=sandboxed \
        --repo_env=PROBE_FORBID_OPTIONAL="$forbid" //:package "//:$variant" "${archives[@]}"
    if [[ $variant == with_tls ]]; then
        cmp bazel-bin/build.zig "$work/package/build.zig"
        cmp bazel-bin/build.zig.zon "$work/package/build.zig.zon"
        cmp bazel-bin/native.zig "$work/package/native.zig"
        prepare mbedtls
    else
        install -m 644 bazel-bin/{build.zig,build.zig.zon,native.zig} root.zig compile.sh "$work/package/"
        if [[ ! -d $work/cares ]]; then prepare cares; fi
    fi
    (
        cd "$work/consumer"
        export PATH="$tools"
        ! command -v bazel || exit 1
        zig build -j4 --summary failures -Dmbedtls="$tls"
        ./zig-out/bin/consumer 2> "$work/zig-result.txt"
        if [[ $tls == false ]] && nm zig-out/bin/consumer | grep ' T mbedtls_version_get_number$'; then
            echo "Unexpected mbedTLS symbol" >&2
            exit 1
        fi
    )
    printf 'CARES_THREADS=%s\nMBEDTLS_VERSION=%s\n' "$threads" "$version" > "$work/expected"
    diff -u "$work/expected" "bazel-bin/$variant.txt"
    diff -u "$work/expected" "$work/zig-result.txt"
    echo "PASS: Bazel and Zig both reported CARES_THREADS=$threads MBEDTLS_VERSION=$version"
}

check plain ON 0
hash=$(awk -F'"' '/\.mbedtls = / {print $4}' bazel-bin/build.zig.zon)
[[ -n "$hash" && ! -e "$work/consumer/zig-pkg/$hash" && ! -e "$work/global/p/$hash.tar.gz" ]]
check with_tls ON 3060600
sed -i 's/-DCARES_THREADS=ON/-DCARES_THREADS=OFF/' recipe.bzl
check plain OFF 0
