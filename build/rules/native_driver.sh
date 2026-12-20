#!/usr/bin/env bash
set -euo pipefail

library=$1
target=$2
init_cache() {
    export ZIG_GLOBAL_CACHE_DIR="$work/global" ZIG_LOCAL_CACHE_DIR="$work/local"
    if [[ -n ${GRPC_TRANSLATE_SEED:-} ]]; then
        mkdir "$ZIG_GLOBAL_CACHE_DIR"
        cp -RL "$GRPC_TRANSLATE_SEED/." "$ZIG_GLOBAL_CACHE_DIR/"
        chmod -R u+w "$ZIG_GLOBAL_CACHE_DIR"
    fi
}
if [[ $library == cpucycles-bindings ]]; then
    bindings=$3
    source=$4
    include=$5
    header=$6
    work=$(mktemp -d "$PWD/$(dirname "$bindings")/work.XXXXXXXX")
    trap 'rm -rf "$work"' EXIT
    init_cache
    tar xzf "$source" -C "$work" --strip-components=1
    printf '%s' "$header" > "$work/bindings.h"
    zig translate-c -lc -target "$target" -I"$work/$include" "$work/bindings.h" > "$bindings"
    exit 0
fi
arch=$3
mode=$4
primary=$5
source=$6
shift 6

if [[ $(uname -s) != Linux || $(uname -m) != "$arch" ||
      ( $target != native && $target != "$arch-linux-gnu" ) ]]; then
    echo "Expected native Linux $arch for $library (target $target)" >&2
    exit 1
fi

work=$(mktemp -d "$PWD/$(dirname "$primary")/work.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
init_cache
zig=$(realpath "$(command -v zig)")
if [[ $library == openssl ]]; then
    include=${GRPC_OPENSSL_INCLUDE:?}
    "$zig" translate-c -lc -target "$target" -O "$mode" -I"$include" "$source" > "$primary"
    exit 0
fi

if [[ $library == cpucycles ]]; then
    output=$primary
    archive=$1
    include=$2
    generated=
    tsan=$3
    ubsan=$4
    shift 4
else
    bindings=$primary
    output=$1
    archive=$2
    include=$3
    generated=$4
    header=$5
    tsan=$6
    ubsan=$7
    shift 7
fi

src="$work/src"
build="$work/build"
mkdir "$src" "$build"
tar xzf "$source" -C "$src" --strip-components=1
includes=("-I$src/$include")
if [[ -n $generated ]]; then
    includes+=("-I$build/$generated")
fi

build_cycles() {
    local -a flags=() args=(-lc -target "$target" -O "$mode" -fPIC -I"$build" "${includes[@]}")
    local option symbol
    while [[ $1 != -- ]]; do
        flags+=("$1")
        shift
    done
    shift
    if [[ $tsan == true ]]; then
        args+=(-fsanitize-thread -fno-omit-frame-pointer)
    fi
    if [[ $ubsan == true ]]; then
        args+=(-fsanitize-c=full -fno-omit-frame-pointer)
    else
        args+=(-fno-sanitize-c)
    fi
    args+=(-cflags "${flags[@]}" -- "$src/$include/wrapper.c")
    {
        printf '#define NUMOPTIONS %d\n#define DEFAULTOPTION (NUMOPTIONS-1)\n' "$#"
        for option; do
            symbol=cpucycles_ticks_${option//-/_}
            printf 'extern long long %s_setup(void);\nextern long long %s(void);\nextern void %s_close(void);\n' \
                "$symbol" "$symbol" "$symbol"
            args+=(-cflags "${flags[@]}" "-Dticks=$symbol" "-Dticks_setup=${symbol}_setup"
                "-Dticks_close=${symbol}_close" -- "$src/$include/$option.c")
        done
        cat <<'EOF'
static struct {
  const char *implementation;
  long long (*ticks_setup)(void);
  long long (*ticks)(void);
  void (*ticks_close)(void);
} options[NUMOPTIONS] = {
EOF
        for option; do
            symbol=cpucycles_ticks_${option//-/_}
            printf '{ "%s", %s_setup, %s, %s_close },\n' "$option" "$symbol" "$symbol" "$symbol"
        done
        echo '};'
    } > "$build/options.inc"
    "$zig" build-lib "${args[@]}" -femit-bin="$build/$archive"
}

if [[ $library == cpucycles ]]; then
    build_cycles "$@"
    cp "$build/$archive" "$output"
    exit 0
else
    builder=$1
    force_source=$2
    config=$3
    build_type=$4
    export CMAKE_BUILD_PARALLEL_LEVEL=${CMAKE_BUILD_PARALLEL_LEVEL:-4}
    if ! bash "$builder" "$library" "$src" "$build" "$build_type" \
        "$zig cc -target $target" "$zig c++ -target $target" "$zig" "$target" \
        "$force_source" "$config" "$tsan" "$ubsan" "${5:-false}" "${6:-false}" \
        > "$work/build.log" 2>&1; then
        cat "$work/build.log" >&2
        exit 1
    fi
    if [[ $library == gperftools ]]; then
        cp "$build/gperftools_force_link.o" "$7"
    elif [[ $library == mbedtls ]]; then
        includes+=("-I$(dirname "$config")")
    fi
fi
cp "$build/$archive" "$output"
printf '%s' "$header" > "$work/bindings.h"
"$zig" translate-c -lc -target "$target" "${includes[@]}" "$work/bindings.h" > "$bindings"
