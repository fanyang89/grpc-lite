# Bazel build and verification

Mise and Required CI build the runtime with Bazel. The generated root
`build.zig` and `build.zig.zon` support both checkout builds and standalone
Zig consumers without Bazel. See the [migration plan](bazel-migration.md)
and [pre-switch inventory](bazel-baseline.md).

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

Mise sets `GRPC_LITE_BUILD_SYSTEM=bazel` for the benchmark,
profiling, coverage, ABI, C++ consumer, official peer, grpcurl and generated-C
scripts. Set the same variable when invoking those scripts outside mise.

Run `python3 build/check_callers.py` to check the literal project build
inventory. The switched tree contains 37 invocations in 23 files:

| Group | Calls | Disposition |
| --- | ---: | --- |
| Fallback | 19 | Fifteen scripts select Bazel with `GRPC_LITE_BUILD_SYSTEM=bazel`. This includes nested task interop, C++ schema staging, soak, HTTP/2, ABI, profiling, benchmark, coverage and transpilation commands. |
| Consumer | 18 | Eight external application calls, seven checkout, matrix and graph checks, SDK timing, system protoc and offline package validation. Checkout comparison uses the original build script from `5855b9f` on current exported sources. Fetch history before running it. |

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
  Run Bazel through `mise exec --` so the pinned executables are on `PATH`.
  Tool discovery skips mise shims to keep sandboxed commands on those versions.
  The Zig installation, host sysroot, system `protoc`, shell utilities and
  OpenSSL installation are local inputs. Use `PKG_CONFIG_PATH` for an
  alternate libssl. Keep shared cache uploads disabled. Tool binaries,
  selected system headers, the Debian package database when present, and
  the OpenSSL libraries and primary header contribute to local cache keys.
  These checks do not cover every sysroot file. After replacing an untracked
  host input in place or moving a checkout between machines, run `bazel clean`
  and remove `.zig-cache/bazel-actions` before rebuilding.

## Incremental and offline builds

```sh
mise exec -- python3 build/check_cache.py --reference
mise exec -- python3 build/check_cache.py --server
mise exec -- python3 build/check_cache.py --switches --rounds 1
mise exec -- bash build/check_offline.sh
```

`mise run check` reports elapsed seconds by phase. The checkout-local
Bazel disk cache keeps previous configurations when a different build
overwrites their output paths. Bazel collects old entries while idle
with targets of 20 GiB and 14 days. This is separate from the dependency
archives in `.zig-cache/dependencies`. Do not upload the action cache
or reuse it across hosts. Use `--disk_cache=` to disable it for one
invocation. The offline and two independent release builds already do so.

`--switches` runs the raw consumer in Debug, ReleaseSafe and UBSan twice
in an isolated checkout. On the second pass all three native libraries
and the Zig executable must come from disk, with no compiler processes.
The test itself must run each time. The check uses a resident server;
the other cache measurements disable disk reuse.

Zig 0.17 builds `maker` and `translate-c` on demand. `ZigHelper` prepares
each once on the execution platform. Package validation and translation
copy the executable and compiler metadata into private writable caches.
The seed contains no downloaded packages. Every unpack action still runs
`zig fetch` and compares the pinned content hash. Recheck the cache
layout in `build/rules/zig_helper.sh` when upgrading Zig.

### ThreadSanitizer runtime

Each TSan executable previously rebuilt Zig's sanitizer and C++ runtime
libraries in its own sandbox. `//:tsan_runtime` now compiles a small C
program once per target and optimization mode. Its `GrpcTsanRuntime`
action archives Zig 0.17's `b` and `h` metadata and final runtime archives.
The explicit Linux GNU target also needs `Scrt1.o` and glibc link stubs.
Cleartext TSan selects that target; TLS uses the native ABI. The action
does not need TLS headers, project sources or package downloads.

Zig executables and SDK tests that link TSan unpack the archive into
separate temporary caches. Zig still compiles and links the programs with
`-fsanitize-thread` and `-fno-omit-frame-pointer`. Static library builds
and the SDK-free C++ stub retain their existing commands. Configurations
without TSan have no runtime preparation action. Recheck the archive
layout when changing the pinned Zig version.

Request the archive explicitly in the regression check because a disk
cache hit on a final executable can skip materializing intermediate files:

```sh
bazel test --nocache_test_results --config=tsan --test_timeout=30 //:core //:async //:raw_consumer
bash build/check_tsan_runtime.sh clear
bazel test --nocache_test_results --config=openssl --config=tsan --test_timeout=30 //:core //:raw_consumer
bash build/check_tsan_runtime.sh openssl
```

The check links a new program in an isolated cache, rejects regenerated
TSan object files and verifies the runtime symbol in Zig, C and C++ tests.

Local Linux x86_64 comparison against `c9918d7`, one sequential pair
with prepared dependencies, system protoc, fresh output bases and CPU
affinity restricted to four logical CPUs (`taskset -c 0-3`). Both ran
the cleartext command above in Bazel batch mode with `--disk_cache=`,
`--remote_cache=` and `--remote_executor=`. A separate verification run
used other CPUs on the same host during part of the comparison.

| Cold TSan build and tests | Before | With runtime reuse |
| --- | ---: | ---: |
| Wall time | 524.88 s | 181.99 s |
| User + system CPU | 1997.22 s | 663.02 s |
| Critical path | 196.18 s | 123.40 s |
| Tests executed and passed | 24 | 24 |

The execution logs had identical test labels and no cache hits. One
37.4 s preparation action supplied a 38 MiB archive to 22 compile actions.
Local wall time fell 65.3%; hosted CI savings remain unmeasured. Separate
OpenSSL and mbedTLS TSan runs passed 19/19 each. Disassembly of core,
raw consumer and C/C++ smoke binaries showed TSan memory access calls.

Three subsequent warm `mise run check` runs took 258.59, 277.79 and
318.50 s (median 277.79 s), with 600, 595 and 595 disk hits. All three
executed 244 Bazel tests and passed the consumer, reproducibility and
HTTP/2 checks. The main job took 97.9–99.2 s. The independent raw Zig
consumer determined wall time in each run (256.0–315.7 s).

The cache check creates a new snapshot and output base per round. It
compares the raw Debug C SDK (`//sdk:c`) with the optional Zig checkout
reference (`zig build install-c-sdk -Dprotobuf=false`). Both start with
prepared dependency archives. The three-round default records elapsed
wall time, build-event action cache hits and misses, and the executed
processes and libcpucycles timings from the JSON execution log. By default
each build includes batch startup. `--server` reuses a server within a
round and shuts it down before removing that round's output base. A warm
server can reuse graph nodes without a disk action cache lookup.
The one-round CI check asserts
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
`//export:check_tracked` checks both generated root files in Required CI.

`check_git_archive.py` checks both committed entry points against the export,
archives HEAD directly, checks for
missing exported files, and serves `git archive` on loopback. Each consumer
fetches the archive over HTTP into a fresh cache. The expected hash comes
from a separate local fetch. For an uncommitted migration, `--worktree`
uses a private index and object directory to include local package inputs
and generated entry points. CI uses the stricter HEAD check. Neither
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
using `--workspace_status_command=build/rules/dist_status.sh`. Direct builds
of `//dist:transpiled_c` and `//:runtime_c` also require
`--define=portable_glibc=true` so C bindings use the release target rather
than the CPU features of whichever core runs `zig translate-c`. Each run of
the reproducibility check uses two separate Bazel output bases. The offline
CMake consumer needs the existing Docker or isolated-runner setup. A dirty
manifest is suitable only for local validation.

The [migration checks](../.github/workflows/bazel-checks.yml) retain the
checkout comparison, cache and offline checks. The [manual Bazel
entry point](../.github/workflows/bazel.yml) runs CI with migration checks
enabled. Keep the standalone probe until one validated release cycle completes.

## Scheduling local verification

`mise run check` validates the checkout and ABI, then takes a read-only
snapshot of `//dist:zig_source` before any configuration switch can change
`bazel-bin`. Raw and typed consumers unpack it into distinct temporary
projects with their own global and local Zig caches. The release job still
builds twice in sequence with independent output bases and caches disabled,
compares the archives and checksums, and runs the offline consumers. The
fourth job serializes the remaining checkout builds and tests.

The default limit is one job per four available CPUs and four GiB of
available memory, up to four jobs. Linux affinity and cgroup v2 ancestor
limits apply. Unsupported hosts fall back to one job. This controls job
admission, not each compiler's thread count. Set `GRPC_LITE_CHECK_JOBS`
to 1–4 to lower the cap, e.g. `GRPC_LITE_CHECK_JOBS=1 mise run check`.
The scheduler prints temporary log paths on launch and replays logs as
jobs finish. Failure or interruption stops queued work, terminates active
process groups and removes the snapshot and logs.

### Local measurements, 2026-12-20

Linux x86_64, 32 logical CPUs, 92 GiB RAM, prepared dependencies and system
protoc. The serial baseline used the same source tree as `651ea3a`. The
parallel prototype took 254.06 s. After a 256.12 s warm-up with the
implemented scheduler, three consecutive `mise run check` runs measured:

| Run | Wall (s) | User + system (s) | Disk hits |
| --- | ---: | ---: | ---: |
| Serial baseline | 656.35 | 896.93 | 593 |
| Four jobs, 1 | 259.70 | 988.02 | 593 |
| Four jobs, 2 | 259.77 | 988.13 | 593 |
| Four jobs, 3 | 260.86 | 990.19 | 593 |

Median wall time fell 60.4% to 259.77 s. Reported CPU time increased
10.2%. The baseline used shell `time`, and parallel runs used GNU `time`;
neither includes all resident Bazel server activity. GNU `time` reported
1196–1208 MiB maximum RSS per run, a single-process high-water mark.
Concurrent processes can use more memory in aggregate. The checkout
action cache occupied 5.3 GiB.

Each measured run passed 15 Bazel test invocations with 244 executions,
nine Zig consumer builds, both cold release builds and their comparison,
six offline consumer tests and all eight HTTP/2 edge cases. On the median
run raw took 257.3 s, release 201.5 s, typed 163.9 s and the main job
95.9 s. Raw consumer compilation determines the overall duration.

### Native consumer costs

The serial run on the `651ea3a` tree built c-ares and nghttp2 five times
each for raw consumers (Debug, ReleaseSafe, TSan, UBSan and ReleaseFast).
Both Debug TLS builds reused those libraries. Typed consumers independently
built Debug and ReleaseSafe copies. The latter two pairs took 16/7 s and
12/3 s respectively; timings overlap. `Config.native` in the generated
package passes optimization, target and sanitizer inputs to
`tools/build_native.sh`. Keep these configurations distinct. Sharing native
outputs between consumers would mask missing inputs in standalone builds.
The next useful measurement is the raw UBSan CMake configuration and
compilation breakdown (30 s for c-ares and 21 s for nghttp2).

## Measuring GitHub Actions

Use `python3 build/ci_time.py RUN_ID ...` with Python 3.11+ and an
authenticated `gh` in this checkout. Supply all workflow IDs for the same
revision to compare total runner usage. The report covers completed first
attempts, excludes skipped jobs, measures wall time from workflow creation to
the last job completion, and sums job durations excluding queue time.
Per-job minute rounding is an estimate, not a billing report.

Baseline for PR #139 (`9b978bc`):

| Workflow | Run ID | Wall minutes | Runner minutes |
| --- | --- | ---: | ---: |
| CI (Required) | 50583198969 | 44.87 | 213.22 |
| Bazel migration | 50583199061 | 40.70 | 249.42 |
| Coverage | 50583198992 | 11.00 | 10.77 |
| Soak | 50583199006 | 9.23 | 9.13 |

Total: 482.53 runner minutes across 43 executed jobs (507 rounded per
job). The subsequent main CI run `50589694074` on `651ea3a` took 29.72
wall minutes and 189.38 runner minutes. Both measurements predate the
scheduling changes; runner speeds vary considerably.

### PR #140 baseline and verification ownership

The measured baseline for `0de26a6` is reproducible with:

```sh
python3 build/ci_time.py 50595843461 50595843444 50595843479 50595843462
```

| Workflow | Wall minutes | Runner minutes |
| --- | ---: | ---: |
| CI (Required) | 24.50 | 231.50 |
| Bazel migration | 26.05 | 244.37 |
| Coverage | 6.47 | 8.67 |
| Soak | 13.15 | 11.08 |

Total: 495.62 runner minutes, 524 rounded per job. For a new PR, pass
the CI and Coverage run IDs for the same SHA. CI contains the migration
and applicable streaming smoke jobs. Compare the `Required` completion
time against 25 minutes, including queue time. The whole run can finish
later. Count every executed job toward the 440 runner-minute budget.

The following mapping uses `2b03000` as the pre-change tree. Unless
specified, the checks run on both `ubuntu-24.04` and `ubuntu-24.04-arm`.
`//:core` includes `//:core_test`; `//:consumers` includes raw and typed.
The CI test commands disable test result caching.

| Previous job or step | Owner after consolidation | Equivalent inputs and remaining checks |
| --- | --- | --- |
| Bazel `callers` and four Core invocations | Required Workflow lint | `python3 build/check_callers.py` inventories the same Git tree once, independent of CPU and optimization. |
| `parity` repository builds and tests | Required Core | `//:programs //sdk:cpp //dist:zig_source` and `//:core //:async //:consumers //export:check` use Debug (previous default) and ReleaseSafe (`--config=safe` sets the same define). Core also runs `//export:check_tracked`, Debug `--config=epoll //:core`, injected fallback and a lockfile diff. |
| Remaining `parity` | Migration parity | Keep raw-only resolution, x64 module propagation without tracked entry points, manifest comparison, mbedTLS core/raw and lockfile checks. |
| `packages` generated C verification | Required Generated C bundle and consumer | The same `check-transpiled-c` script builds twice with independent cold output bases. Explicit GNU targets match the former host defaults. The no-Zig job downloads that architecture's archive and checksum and runs `run_cmake_c.sh` offline. Checkout comparison and both Zig archives remain separate. |
| `peers` ABI and C++ SDK; x64 Package consumer C++ | Required ReleaseSafe Core | `test-c-abi` invokes `run_abi.sh`; `test-consumer-cpp` invokes `run_cpp.sh` against `//sdk:cpp` and the C++ server already built by `//:programs`. Install protobuf development files before the host fingerprint is taken. Keep raw, typed and system protoc checks in Package consumer. |
| `peers` grpcurl, official peers, TLS and framing | Required Interop | Run `interop.sh`, `run_unary.sh` and `run_tls.sh` (callback and task), `run_http2.sh` and `run_http2_edge.sh`. Use pinned OpenSSL 4 for `--config=openssl //:core_test //:raw_consumer`. ARM64 also keeps `--ipv6-cleartext`. |
| `instrumentation` cleartext | Required x64 Sanitizer and Gperftools | Both `--config=tsan` and `--config=ubsan` run core and raw; retain TSan async. `--config=profile` covers both libraries. Preserve profiler-only `--define=tcmalloc=false` with environment test, and allocator-only `--define=tcmalloc=true` with C API smoke. |
| `exported-configurations` x64 Bazel TLS instrumentation | Required TLS | Add raw to core for OpenSSL 3.5, OpenSSL 4 and mbedTLS, each with TSan and UBSan. ARM64 OpenSSL 4 and mbedTLS Bazel UBSan stay in migration. All nine extracted standalone Zig configurations still run `build/check_matrix.sh`. |
| Bazel and PR Soak dependency preparation and offline build; PR/main Coverage offline build | CI dependencies and Required offline | One verified `zig-dependencies` artifact per CI run. Migration and smoke download private copies. Keep the separate network-disabled Bazel rebuild in `build-behavior`. Coverage prepares its own inputs to isolate Codecov OIDC permissions from read-only release validation. |

Manual Coverage and scheduled/manual Soak still prepare and verify their
own dependencies. PR smoke uses the original paths plus `ci.yml` and
defaults to running if the merge base is unavailable. Standalone CI and
release tag validation retain their Required jobs. Manual Bazel dispatch
also runs those jobs to include the checks moved out of migration.

**Estimate:** PR #140 spent 19.14 runner minutes on repeated parity tests,
9.73 on repeated C verification, 19.08 on peers, 9.05 on instrumentation,
19.88 on x64 Bazel TLS instrumentation, 20.82 on repeated preparation and
offline jobs, and 0.13 on callers. Removing those intervals leaves 397.78
minutes before transferred work and timing variation. This leaves about
42 minutes for added work within the budget. Re-measure on hosted runners;
OpenSSL 3.5 TSan and Package consumer took 21.47 and 22.37 minutes alone.

Local verification on Linux x86_64 with prepared dependencies and system
protoc took 253.95, 258.67 and 258.68 s (warm median 258.67 s). Each run
reported 593 disk hits, 244 test executions across 15 Bazel invocations,
nine consumer builds, both independent C builds, six offline consumer
tests and all eight HTTP/2 edge cases. The local scheduler is unchanged.
Nine additional commands extracted from the revised CI jobs passed all
86 uncached test executions on x86_64 (system OpenSSL 4.0.4, mbedTLS,
cleartext sanitizers and allocator variants). The pinned OpenSSL builds
and ARM64 jobs still require hosted verification.

## Local check timings, 2026-12-20

On Linux x86_64, `mise run check` took 33m50s to prime the cache.
With prepared dependencies, system protoc and unchanged sources:

| Runs | Wall times | Median |
| --- | --- | --- |
| Historical pre-push logs (`cee80de`, `92439dc`, `144f278`) | 44:01, 39:30, 39:05 | 39:30 |
| Warm checkout with disk caching and Zig helper seeds | 11:03, 10:54, 10:50 | 10:54 |

Each run executed 244 Bazel tests and all eight HTTP/2 edge cases.
The warm runs reported 591, 591 and 593 disk hits. The cache occupied
5.3 GiB. The historical runs used different revisions and uncontrolled
initial cache states. On the median warm run, isolated raw and typed
consumers took 233 s and 144 s; release verification took 179 s.

In a separate local comparison with fresh output bases, batch mode,
disk and remote caches disabled, `bazel test --config=safe
--nocache_test_results //:raw_consumer //:typed_consumer
//:official_proto_test` passed 3/3 on both versions. Wall time fell from
205.70 s on `144f278` to 91.93 s with the changes. This single pair
measures a subset of the CI workload, not hosted runner time.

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
