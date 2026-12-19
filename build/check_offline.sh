#!/usr/bin/env bash
# Prime the repository cache separately, then compile in a fresh network namespace.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .zig-cache
work=$(mktemp -d "$PWD/.zig-cache/offline-bazel.XXXXXX")
cleanup() {
    find "$work" -type d ! -perm -u+w -exec chmod u+w {} +
    rm -rf "$work"
}
trap cleanup EXIT

targets=(//:programs //sdk:cpp //:gperftools_test //:mbedtls //dist:zig_source)
flags=(--config=profile --config=openssl --lockfile_mode=error --symlink_prefix="$work/links-"
    --repo_contents_cache= --disk_cache= --remote_cache= --noshow_progress)
bazel --batch --output_base="$work/prepare" build --nobuild "${flags[@]}" "${targets[@]}"

# Batch mode prevents a server outside the namespace from running the build.
if unshare -Urn true 2>/dev/null; then
    isolate=(unshare -Urn --)
elif [[ ${GITHUB_ACTIONS:-} == true ]]; then
    isolate=(sudo -n unshare --net -- runuser -u "$(id -un)" -- env
        "PATH=$PATH" "PKG_CONFIG_PATH=${PKG_CONFIG_PATH:-}" "LD_LIBRARY_PATH=${LD_LIBRARY_PATH:-}"
        "GRPC_LITE_DEPENDENCY_CACHE=${GRPC_LITE_DEPENDENCY_CACHE:-$PWD/.zig-cache/dependencies}")
else
    echo "Cannot create a private network namespace; offline verification requires unshare -Urn" >&2
    exit 1
fi
# shellcheck disable=SC2016 # Expand the command inside the namespace.
"${isolate[@]}" bash -euc '
    [[ $(tail -n +3 /proc/net/dev | cut -d: -f1 | tr -d " ") == lo ]] || {
        echo "Unexpected network interfaces in offline build" >&2
        exit 1
    }
    exec "$@"
' offline bazel --batch --output_base="$work/build" build \
    --noexperimental_collect_system_network_usage --repository_disable_download \
    --nosandbox_default_allow_network "${flags[@]}" "${targets[@]}"
lib="$work/links-bin/sdk/lib"
nm -g --defined-only "$lib/libgrpc_lite.a" > "$work/static.symbols"
nm -D --defined-only "$lib/libgrpc_lite.so" > "$work/shared.symbols"
for kind in static shared; do
    grep -E ' T grpc_lite_abi_version$' "$work/$kind.symbols"
done
echo "PASS: fresh Bazel output base, downloads disabled, isolated network"
