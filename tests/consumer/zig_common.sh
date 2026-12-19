#!/usr/bin/env bash
# Shared package preparation for isolated Zig consumers. The caller supplies
# project_root, work_dir, archive, and global_cache and owns cleanup.

# Import only requested packages so lazy integrations stay absent until tested.
prefetch_prepared_package() {
    local expected_hash=$1
    cp "$GRPC_LITE_DEPENDENCY_CACHE/p/$expected_hash.tar.gz" "$global_cache/p/"
    mkdir -p "$global_cache/p/$expected_hash"
    tar --extract --gzip --file "$global_cache/p/$expected_hash.tar.gz" \
        --strip-components=1 --directory "$global_cache/p/$expected_hash"
}

prefetch_url_package() {
    local url=$1
    local expected_hash=$2
    local archive_name=$3
    if [[ -n "${GRPC_LITE_DEPENDENCY_CACHE:-}" ]]; then
        prefetch_prepared_package "$expected_hash"
        return
    fi
    local dependency_archive="$work_dir/$archive_name"
    local package_dir="$global_cache/p/$expected_hash"

    curl --fail --location --silent --show-error --output "$dependency_archive" "$url"
    local actual_hash
    actual_hash=$(ZIG_GLOBAL_CACHE_DIR="$global_cache" zig fetch "$dependency_archive")
    if [[ "$actual_hash" != "$expected_hash" ]]; then
        printf 'package hash mismatch for %s: expected %s, got %s\n' \
            "$archive_name" "$expected_hash" "$actual_hash" >&2
        exit 1
    fi
    mkdir -p "$package_dir"
    tar --extract --gzip --file "$dependency_archive" --strip-components=1 --directory "$package_dir"
    tar --create --gzip --file "$global_cache/p/$expected_hash.tar.gz" --directory "$package_dir" .
}

prefetch_zigfetch_url_package() {
    local url=$1
    local expected_hash=$2
    local archive_name=$3
    if [[ -n "${GRPC_LITE_DEPENDENCY_CACHE:-}" ]]; then
        prefetch_prepared_package "$expected_hash"
        return
    fi
    local output
    local actual_hash

    output=$(ZIG_GLOBAL_CACHE_DIR="$global_cache" zigfetch "$url" 2>&1)
    actual_hash=${output##*$'\n'}
    if [[ "$actual_hash" != "$expected_hash" ]]; then
        printf 'package hash mismatch for %s: expected %s, got %s\n' \
            "$archive_name" "$expected_hash" "$actual_hash" >&2
        exit 1
    fi
    curl --fail --location --silent --show-error \
        --output "$global_cache/p/$expected_hash.tar.gz" "$url"
}

package_pin() {
    local manifest="$package_source/build.zig.zon" parent_hash
    if [[ -n ${3:-} ]]; then
        parent_hash=$(package_pin "$3" hash)
        manifest="$global_cache/p/$parent_hash/build.zig.zon"
    fi
    python3 -B "$project_root/tests/consumer/manifest_pin.py" "$manifest" "$1" "$2"
}

prefetch_package() {
    local name=$1 url hash
    url=$(package_pin "$name" url "${2:-}")
    hash=$(package_pin "$name" hash "${2:-}")
    # Use GitHub's archive origin for transitive tarballs, as in prepare_dependencies.py.
    if [[ $url =~ ^https://github\.com/([^/]+/[^/]+)/archive/(.+)\.tar\.gz$ ]]; then
        url="https://codeload.github.com/${BASH_REMATCH[1]}/tar.gz/${BASH_REMATCH[2]}"
    fi
    case "$name" in
        cpucycles|mbedtls) prefetch_zigfetch_url_package "$url" "$hash" "$name.tar.gz" ;;
        *) prefetch_url_package "$url" "$hash" "$name.tar.gz" ;;
    esac
}

prefetch_native_packages() {
    prefetch_package nghttp2
    prefetch_package cares
    prefetch_package cpucycles
    prefetch_package nanozlog
    prefetch_package zeit nanozlog
}

package_worktree() {
    git -C "$project_root" archive HEAD | tar -x -C "$package_source"
    git -C "$project_root" diff --binary HEAD >"$work_dir/worktree.patch"
    if [[ -s "$work_dir/worktree.patch" ]]; then
        git -C "$package_source" apply --whitespace=nowarn "$work_dir/worktree.patch"
    fi
    while IFS= read -r -d '' path; do
        mkdir -p "$package_source/$(dirname "$path")"
        cp -a "$project_root/$path" "$package_source/$path"
    done < <(git -C "$project_root" ls-files --others --exclude-standard -z)
    tar -czf "$archive" -C "$package_source" .
}

prepare_package() {
    if [[ ${GRPC_LITE_BUILD_SYSTEM:-zig} == bazel && -z ${GRPC_LITE_ZIG_ARCHIVE:-} ]]; then
        (cd "$project_root" && bazel build //dist:zig_source)
        local version
        version=$(python3 "$project_root/tools/check_release_version.py")
        GRPC_LITE_ZIG_ARCHIVE="$project_root/bazel-bin/zig_export/grpc-lite-$version.tar.gz"
    fi
    package_source="$work_dir/package"
    mkdir -p "$package_source"
    if [[ -n ${GRPC_LITE_ZIG_ARCHIVE:-} ]]; then
        # Keep the exact archive bytes for Zig. Inspect a separate extraction
        # for the manifest, tutorial and consumer sources.
        cp -- "$GRPC_LITE_ZIG_ARCHIVE" "$archive"
        tar -xzf "$archive" -C "$package_source"
        if [[ ! -f "$package_source/build.zig.zon" ]]; then
            local roots=("$package_source"/*/build.zig.zon)
            if [[ ${#roots[@]} != 1 || ! -f ${roots[0]} ]]; then
                echo 'expected a Zig package at the archive root or one level below' >&2
                exit 1
            fi
            package_source=${roots[0]%/*}
        fi
    else
        package_worktree
    fi
    package_url=${GRPC_LITE_ZIG_URL:-"file://$archive"}
    if [[ -n ${GRPC_LITE_ZIG_URL:-} ]]; then
        # Resolve the local reference separately so the consumer must fetch
        # the URL with an empty cache and validate it against the archive.
        package_hash=$(ZIG_GLOBAL_CACHE_DIR="$work_dir/reference-cache" zig fetch "$archive")
    else
        package_hash=$(ZIG_GLOBAL_CACHE_DIR="$global_cache" zig fetch "$archive")
    fi
}
