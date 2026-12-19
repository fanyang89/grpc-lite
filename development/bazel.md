# Bazel build and verification

The root Bazel workspace builds the runtime directly. The existing checkout
`zig build` steps and release workflow remain the reference during the
[migration](bazel-migration.md). See the [caller inventory](bazel-baseline.md)
before changing a default. No Bazel installation is needed by applications
using the exported Zig source archive.

## Local build

Use a native Linux x86_64 or ARM64 host. Run `mise install` and
`mise run bootstrap` on a fresh checkout. Install `protoc` for typed targets.
Use `mise exec --` before `bazel` outside a mise-activated shell.

```sh
mise run bazel-build
mise run bazel-test
bazel test --repo_env=GRPC_LITE_BAZEL_RAW_ONLY=1 //:raw_consumer
bazel test --config=safe //:core //:async //:consumers
bazel test --config=epoll //:core_test
bazel test --config=openssl //:core_test //:raw_consumer
bazel test --config=mbedtls //:core_test //:raw_consumer
bazel test --config=ubsan //:core_test //:raw_consumer
bazel test --config=tsan //:core_test //:raw_consumer
bazel test --config=profile //:gperftools_test //:profile_env_test
```

`//:programs` builds examples, benchmarks, fixture servers and official
peers. `//sdk:c` and `//sdk:cpp` stage files under `bazel-bin/sdk`. Point
`CMAKE_PREFIX_PATH` at that directory after building `//sdk:cpp`.
The staged headers can be symlinks; use `cp -RL` to copy the package.
`//grpc:raw` and `//grpc:typed` currently alias the executable consumers.
`//:core` includes the C and C++ suites and lifecycle harness. `//:async`
adds the zio suites. Add `--nocache_test_results` to execute every test.
Use `--define=optimize=ReleaseFast` for a benchmark build.

`GRPC_LITE_BUILD_SYSTEM=bazel` selects the parallel path in the benchmark,
profiling, coverage, ABI, C++ consumer, official peer, grpcurl and generated-C
scripts. Regular `mise run build`, `mise run test` and `mise run check`
still exercise the reference graph.

Run `python3 build/check_callers.py` to check the literal project build
inventory. The pre-switch tree contains 79 invocations in 25 files:

| Group | Calls | Disposition |
| --- | ---: | --- |
| Reference | 45 | `mise.toml` (17), `.mise/tasks/check` (16), Required CI (10), offline dependency validation (1) and the SDK timing reference (1). Switch repository tasks together at P5, retaining independent Zig package validation. |
| Fallback | 19 | Fifteen scripts select Bazel with `GRPC_LITE_BUILD_SYSTEM=bazel`. This includes nested task interop, C++ schema staging, soak, HTTP/2, ABI, profiling, benchmark, coverage and transpilation commands. |
| Consumer | 15 | Keep the eight external application calls and the seven checkout, matrix and graph checks on Zig. The checkout comparison needs a fixed reference when P5 replaces the root files. |

The inventory scans tracked and unignored files, including shell command
substitutions and argument lists. It excludes Markdown, vendored sources,
the historical probe and compiler subcommands such as `build-exe`.
It detects count changes by file and missing fallback selectors. Review
dynamic command construction and changes that preserve those counts manually.
No repository caller of `dep.artifact()` was found.

## Ownership and dependency inputs

- [Sources](../build/defs/sources.bzl) lists versions, raw archive SHA-256
  and Zig package hashes. The repository rules use original archives named
  `<zig_hash>.tar.gz` under `GRPC_LITE_DEPENDENCY_CACHE` or
  `.zig-cache/dependencies`, then the pinned URL if absent. A corrupt local
  archive fails validation. `p/` holds Zig's repacked cache and cannot
  substitute for the original archives.
- [Modules](../build/defs/modules.bzl) lists imports in dependency order.
  [Native recipes](../build/defs/native.bzl) drive C bindings, system links
  and libcpucycles selection together with [features](../build/defs/features.bzl).
  `bash build/check_graph.sh` changes a module root in a temporary source
  snapshot that omits both tracked Zig entry points. It builds and runs the
  raw application and checks that the generated entry point changed too.
- [Local tools](../build/rules/repositories.bzl) validate mise versions.
  The Zig installation, host sysroot, system `protoc`, shell utilities and
  OpenSSL installation are local inputs. Use `PKG_CONFIG_PATH` for an
  alternate libssl. Keep shared cache uploads disabled. Clean the Bazel
  output base after replacing a system library in place.

## Incremental and offline builds

```sh
mise exec -- python3 build/check_cache.py --reference
mise exec -- python3 build/check_cache.py --server
mise exec -- bash build/check_offline.sh
```

The cache check creates a new snapshot and output base per round. It
compares the raw Debug C SDK (`//sdk:c`) with the optional pre-switch
reference (`zig build install-c-sdk -Dprotobuf=false`). Both start with
prepared dependency archives. The three-round default records elapsed
wall time, build-event action cache hits and misses, and the executed
processes and libcpucycles timings from the JSON execution log. By default
each build includes batch startup. `--server` reuses a server within a
round and shuts it down before removing that round's output base. A warm
server can reuse graph nodes without a disk action cache lookup.
It disables disk and remote action caches. The one-round CI check asserts
action reuse without a wall-clock threshold.

Each round shifts the line numbers in `src/root.zig`, then adds
`-fno-omit-frame-pointer` to libcpucycles. The first edit must recompile
the two Zig libraries without rebuilding native inputs. The second must
rebuild only libcpucycles among native inputs. Its `GrpcTranslate` action
must run exactly once on the cold build: the public header uses neither
`options.inc` nor the per-implementation compiler flags. Changing the optional
mbedTLS URL must run no processes; optional repository resolution fails
immediately under `GRPC_LITE_BAZEL_RAW_ONLY=1`. Only this last step permits
a lockfile update inside the temporary snapshot.

The offline check first resolves repositories with `--nobuild`. It then
starts a separate batch process in a network namespace with only loopback,
an empty output base, repository downloads disabled and no shared action
cache. It builds the programs, C++ SDK, profiler test, mbedTLS and Zig
export with the OpenSSL and profiling configurations, and checks for
`grpc_lite_abi_version` in both SDK libraries. This requires a populated
Bazel repository cache, including registry metadata, and Linux `unshare`.
An empty registry cache cannot resolve Bzlmod offline.

## Zig package

```sh
bazel build //dist:zig_source //:demo_proto
bazel test //export:check
GRPC_LITE_ZIG_ARCHIVE=$(realpath bazel-bin/zig_export/grpc-lite-*.tar.gz)
export GRPC_LITE_ZIG_ARCHIVE
export GRPC_LITE_DEPENDENCY_CACHE="$PWD/.zig-cache/dependencies"
export GRPC_LITE_EXPECTED_PROTO="$PWD/bazel-bin/demo.pb.zig"
export GRPC_LITE_SYSTEM_PROTOC=1
export GRPC_LITE_CONSUMER_QUICK=1
bash tests/consumer/run_raw.sh
bash tests/consumer/run_typed_async.sh
bash build/check_checkout.sh
python3 build/check_git_archive.py
for group in runtime allocator openssl mbedtls; do
    bash build/check_matrix.sh "$group"
done
```

The archive contains formatted `build.zig` and `build.zig.zon`. The raw
consumer checks that lazy dependencies stay absent. The typed consumer
compiles the tutorial and compares generated sources. Unset
`GRPC_LITE_CONSUMER_QUICK` for the longer consumer matrix on x86_64.
`//export:check` validates the staged archive and negative fixtures.
`build/check_checkout.sh` compares step names and option signatures in
four configurations, runs the exported checkout's tests with zio, compares
installed paths and symlinks, checks headers, CMake files and schemas byte
for byte, and exercises C output. The program and SDK test definitions in
[targets.bzl](../build/defs/targets.bzl) feed both builds.
`//export:check_tracked` is reserved for the root switch. Keep the current
entry points as the reference until the migration gates pass.

`check_git_archive.py` uses a private Git index and object directory. It
substitutes the two generated entry points in the HEAD tree, checks for
missing exported files, and serves `git archive` on loopback. Each consumer
fetches the archive over HTTP into a fresh cache. The expected hash comes
from a separate local fetch. For an uncommitted migration, `--worktree`
also includes local package inputs. CI uses the stricter HEAD check. Neither
mode publishes a commit or tests the public release URL.

The configuration jobs test both native runners. The runtime group covers
ReleaseSafe with zio, epoll, the `-Dio_uring` shorthand, UBSan and x86_64
TSan. The allocator group checks the default pair and both overrides.
Each TLS group runs Debug, ReleaseSafe, UBSan and x86_64 TSan. CI selects
OpenSSL 4 on both runners and also 3.5 on x86_64. Nine cleartext tests
require TLS; allocator-specific tests skip unavailable profiling features.

## Release rehearsal

```sh
GRPC_LITE_BUILD_SYSTEM=bazel mise run test-consumer-cmake-c
```

The packaging script passes stable Git provenance to `//dist:transpiled_c`
using `--workspace_status_command=build/rules/dist_status.sh`. Each run of
the reproducibility check uses two separate Bazel output bases. The offline
CMake consumer needs the existing Docker or isolated-runner setup. A dirty
manifest is suitable only for local validation.

The separate [Bazel workflow](../.github/workflows/bazel.yml) leaves the
existing Required job intact. The switch still requires both native runners,
the remaining configuration and peer comparisons, clean release rehearsal,
and the original pre-push checks. Keep the reference jobs until those
checks pass; the standalone probe can be removed after a release cycle.

## Local evidence, 2026-12-19

Linux x86_64, Zig 0.17.0, Bazel 9.3.3, working tree based on `5855b9f`.
These results describe the parallel build. No release was published.

| Check | Result |
| --- | --- |
| Independent snapshot, renamed module root, no tracked Zig entry points | Raw consumer and export checks passed; rendered root was `src/graph_probe.zig`. |
| Debug, uncached test execution | 26 Bazel test targets passed. The cleartext transport binary reported 320 passed, 9 skipped, 0 failed. |
| ReleaseSafe | All 25 core, async and consumer targets passed with test caching disabled. CMake C++ consumer passed, including the 256 KiB payload, metadata and deadlines. |
| Native configurations | Core transport and raw consumer passed separately with OpenSSL, mbedTLS, TSan and UBSan. Both gperftools tests passed. Both adapters rejected TSan with tcmalloc or UBSan. |
| Network interop | grpcurl echo, callback and task grpc-go peers passed over cleartext, TLS and mTLS. The callback TLS harness reported 76 passes, including both mTLS directions and rejection of missing, untrusted and expired client identities. All required HTTP/2 framing cases and all eight edge cases passed. |
| Standalone Zig archive | Raw Debug and typed Debug passed, with identical generated `demo.pb.zig`. Used prepared dependencies and system protoc. The generated manifest matched the tracked file byte for byte. A standalone TLS install and cleartext transport tests passed. |
| Exported checkout | The sibling path consumer passed. Step names and option signatures matched for raw, typed, zio and transpiled C. The zio install and test run completed 124 steps (406 tests passed, 9 skipped). Installed paths, symlink targets, headers, CMake files and schemas matched. Both C sources and `zig.h` were emitted. |
| Checkout configurations | Raw tests passed with epoll, OpenSSL, mbedTLS, profiler alone and tcmalloc alone. The manifest now includes `benchmarks/` for the default typed install and tests. |
| Export matrix | All 20 x86_64 runs succeeded: five runtime, three allocator and four each for OpenSSL 3.5.9, OpenSSL 4.0.4 and mbedTLS. Each OpenSSL run passed 390 tests; each mbedTLS run passed 392. |
| Direct TLS instrumentation | OpenSSL and mbedTLS each passed `core_test` and `raw_consumer` under TSan and UBSan with test caching disabled. TLS TSan uses the host ABI to match system library requirements. |
| Git archive rehearsal | Both HTTP consumers fetched the local `--worktree` archive and passed. Strict HEAD validation detected the uncommitted `tests/consumer/manifest_pin.py`; repeat without `--worktree` on the migration commit. |
| Offline Bazel build | After repository preparation, the isolated build completed 112 actions (37 sandbox processes). Both SDK libraries exported `grpc_lite_abi_version`. The C and C++ static smoke tests passed with OpenSSL and profiling. The packager rejected a shared object supplied as the runtime alongside a valid c-ares archive. |
| Operational scripts | The one-second Bazel unary benchmark completed without errors. The pinned kcov container reported 15,571 covered lines out of 16,088 using the portable glibc target and DWARF source path mapping. |
| SDK | ABI 1.6 check passed against v0.5.0 (56 exports and 10 structures); SONAME `libgrpc_lite.so.1`. The released-header consumer passed on IPv4 and IPv6. |
| Generated C | Two fresh Bazel output bases produced the same archive and sidecar. SHA-256 `42bb69c8b7178a510345db31b65c824372d50a9d583082b4df1a4e47d64b01a3` for the local dirty manifest. All six Docker consumer tests passed with networking disabled and no Zig. |

The first Docker run failed while parsing an extracted c-ares CMake file
under `/tmp`. The pinned source hash matched. Retrying the same archive
with `GRPC_LITE_CMAKE_WORK_ROOT` set to an existing disk-backed directory
succeeded. The variable changes only the test workspace.

### Raw Debug C SDK: three-round medians

The initial `--reference` run and the separate batch and server runs after
splitting libcpucycles translation used the same x86_64 host. Durations
include process startup. The Zig reference used four jobs. Cold refers to
build outputs and action caches; dependency archives were already available.

| Change | Initial batch (s) | Batch (s) | Server (s) | Zig reference (s) | Batch hits / misses | Native / Zig compilations |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Cold build | 95.893 | 95.117 | 94.994 | 107.633 | 0 / 15 | 3 / 2 |
| None | 1.471 | 1.470 | 0.070 | 0.043 | 14 / 1 | 0 / 0 |
| `src/root.zig` | 4.308 | 4.301 | 2.866 | 1.317 | 10 / 5 | 0 / 2 |
| libcpucycles compiler flag | 38.483 | 4.419 | 3.035 | 2.039 | 9 / 6 | 1 / 2 |
| Optional mbedTLS URL | 1.540 | 1.571 | 0.330 | — | 14 / 1 | 0 / 0 |

All three rounds had identical action counts. The unchanged and optional
cases spawned no build processes. Both source and flag edits reran archive
assembly and SDK staging. The flag edit rebuilt only `//:cpucycles` among
native dependencies. Before the split, a standalone replay spent 0.153 s
in `build-lib` and 33.908 s in `translate-c` with a private empty cache;
repeating translation with the same cache took 0.021 s. After the split,
the server's cold translation took 35.672 s. The flag edit reused that
output and spent 0.135 s compiling libcpucycles. The full server rebuild
still took 0.996 s longer than the original Zig reference.
