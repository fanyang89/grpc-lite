#!/usr/bin/env bash
set -euo pipefail
source_dir=$1
output=$2
zig=$3
target=$4
backend=$5
shift 5
mkdir -p "$output"
export CC="$zig cc -target $target"
trap 'tail -50 "$output/build.log" >&2' ERR
case "$backend" in
    cpucycles)
        flags=(-target "$target" -std=gnu99 -D_GNU_SOURCE=1 -fwrapv -fvisibility=hidden -fno-sanitize=undefined)
        {
            echo "#define NUMOPTIONS $#"
            echo '#define DEFAULTOPTION (NUMOPTIONS-1)'
            for impl in "$@"; do
                sym="cpucycles_ticks_${impl//-/_}"
                echo "extern long long ${sym}_setup(void), $sym(void); extern void ${sym}_close(void);"
            done
            echo 'static struct { const char *implementation; long long (*ticks_setup)(void); long long (*ticks)(void); void (*ticks_close)(void); } options[NUMOPTIONS] = {'
            for impl in "$@"; do
                sym="cpucycles_ticks_${impl//-/_}"
                echo "{\"$impl\", ${sym}_setup, $sym, ${sym}_close},"
            done
            echo '};'
        } > "$output/options.inc"
        for impl in "$@"; do
            sym="cpucycles_ticks_${impl//-/_}"
            "$zig" cc "${flags[@]}" -Dticks="$sym" -Dticks_setup="${sym}_setup" \
                -Dticks_close="${sym}_close" -c "$source_dir/cpucycles/$impl.c" -o "$output/$impl.o"
        done
        "$zig" cc "${flags[@]}" -I"$output" -c "$source_dir/cpucycles/wrapper.c" -o "$output/wrapper.o"
        "$zig" ar rcs "$output/libcpucycles.a" "$output"/*.o
        ;;
    cmake)
        cmake -G Ninja -S "$source_dir" -B "$output" \
            -DCMAKE_BUILD_TYPE=Debug -DCMAKE_C_FLAGS=-fno-sanitize=undefined "$@" >"$output/build.log" 2>&1
        cmake --build "$output" --parallel 4 >>"$output/build.log" 2>&1
        ;;
    make)
        cp -rL "$source_dir" "$output/source"
        make -C "$output/source/$1" -j4 "$2" CC="$CC" AR="$zig ar" AR_DASH= \
            CFLAGS="-O0 -g -fno-sanitize=undefined" >"$output/build.log" 2>&1
        ;;
    *) echo "Unknown backend: $backend" >&2; exit 1 ;;
esac
