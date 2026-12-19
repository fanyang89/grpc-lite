# Bazel migration: stage 0 reference

Reference: `5855b9f82433f2ae8f09bcddd039ee69e46fbb17` (grpc-lite 0.8.0).
This inventory describes that tree. Destination labels refer to the
[migration proposal](bazel-migration.md); they do not imply implemented
targets. Only the observations under **Reference run** are execution results.

## Scope and audit method

Inspect the fixed revision even after changing the checkout:

```sh
git grep -nE 'zig build|zig-out/|\.artifact\(' 5855b9f -- ':!vendor'
git show 5855b9f:build.zig
git show 5855b9f:mise.toml
git show 5855b9f:.mise/tasks/check
git ls-tree -r --name-only 5855b9f .github .mise/tasks
```

The literal `zig build` search finds 21 non-Markdown files outside `vendor`
(including the two external Zig builds). The tables include their wrappers
and consumers. No `.artifact(` call was found there; this says nothing about
out-of-tree callers. `build.zig` constructs the `run-zio-*` names in a loop.
The `run` in the getting-started tutorial belongs to the application.
Historical commands in `development/records.md` and `development/evidence/`
are reproduction instructions. Vendored libxev has its own build and CI.

## Reference run

Use `git archive 5855b9f` extracted into an empty directory, a private
`ZIG_GLOBAL_CACHE_DIR` seeded with prepared `p/*.tar.gz`, and the mise
toolchain. The directory has no Git metadata; packaging needs a separate
clean Git checkout. Record platform, build options and generated files:

```sh
zig version
uname -m
zig build --summary all -j4
find zig-out -not -type d | LC_ALL=C sort
readelf -d zig-out/lib/libgrpc_lite.so | grep SONAME
sha256sum .zig-cache/generated/demo.pb.zig \
  .zig-cache/generated-interop/grpc/testing.pb.zig \
  zig-out/include/grpc_lite/grpc_lite.h
zig build gen-proto gen-interop-proto gen-grpcpp --summary all -j4
zig build test-streaming-lifecycle -Dprotobuf=false --summary all -j4
zig build install-cpp-interop-protos install-cpp-e2e-server --prefix "$PWD/fixtures" --summary all -j4
```

Observed on Linux x86_64, Zig 0.17.0, Debug, prepared archives, 2026-12-19:

- Generation succeeded (14/14 build steps). The lifecycle invocation also
  succeeded (14/14 build steps): `normal` returned `ok`, `interrupt` returned
  `cancelled`, and `pre_handler_failure` returned the expected `unimplemented`
  with `handler_started=0`. Step counts are not test counts.
- The separate fixture install succeeded (18/18 steps) and produced the
  C++ E2E server and three interop schemas listed below.
- The partial default install contained eight executables, 24 headers, two
  CMake files and three shared-library entries. `readelf` reported SONAME
  `libgrpc_lite.so.1`. SHA-256 observations:

```text
d2d6fd4e882533dea1068c54264b142ac7708179ff6ff285344567dc387f7431  generated/demo.pb.zig
94fe41d18d84ce4908e088fac6dd9bdd56d49112296d848f0c44d273b8cfa030  generated-interop/grpc/testing.pb.zig
78bc60ea104aabf7638c612566e2520bdec4be19eccdbc30605a1775a0fcabc1  generated-grpcpp/cpp_codegen.grpc.pb.cc
a745d8b65ec2658fc0a0ccec8479bb2c37ed127750988afa2e172063a6dfd60d  generated-grpcpp/cpp_codegen.grpc.pb.h
ce09da5990d433a9f73f6ac6282cd25001f9545f3d2d0e7a4089295a077acc98  include/grpc_lite/grpc_lite.h
```

**Reference failure:** the default install reported `45/48 steps succeeded
(1 failed)` twice in the home-directory build root. `tools/package_static_library.sh`
reported `LLVM ERROR: IO failure on output stream: Quota exceeded` while
assembling `libgrpc_lite.a`. The script uses a separate temporary directory;
an independent `/tmp` cache copy also encountered a quota limit. Repeat on
a runner with sufficient temporary storage before comparing static SDKs.

## Root steps, installed files and proposed owners

Paths below are relative to the install prefix (`zig-out` by default).
The root defaults to protobuf on; a dependency defaults to off. TLS, zio
and profiling are opt-in. `tcmalloc` defaults to the gperftools setting.
See `build.zig:38–125,217–317,326–678,687–1088` at the reference revision.

| Step or condition | Output or execution contract | Proposed owner |
| --- | --- | --- |
| `install-c-sdk` and default install | `include/grpc_lite/grpc_lite.h`, flattened `lib/libgrpc_lite.a`, shared `lib/libgrpc_lite.so.1.0.0` with `.so.1` and `.so` links | `//sdk:c`; preserve `tools/package_static_library.sh` inputs and link order |
| Default install, including raw | `include/grpcpp/**`, `include/grpc_lite/grpc_lite.hpp`, `include/grpc_lite/cpp/**`, `lib/cmake/grpc_lite/grpc_liteConfig{,Version}.cmake` | `//sdk:cpp` plus prefix staging |
| Default install, `run-streaming-lifecycle`, `test-streaming-lifecycle` | `bin/grpc-lite-streaming-lifecycle`, pass-through arguments; shell smoke covers `normal`, `interrupt`, `pre_handler_failure` | Raw example and `//tests:core`; keep documented run step |
| Protobuf install | `bin/protoc-gen-grpc_lite_cpp`, `bin/grpc-lite-{echo,interop,benchmark}-{server,client}` | `//tools:protoc_gen_grpc_lite_cpp`, typed examples, peer and benchmark binaries |
| zio install, `run-zio-unary`, `run-zio-stream`, `run-zio-server` | `bin/zio-unary-client`, `bin/zio-stream-client`, `bin/zio-server` | Raw task examples; preserve documented commands |
| zio + protobuf install, `run-zio-typed`, `task-interop-server`, `task-interop-client` | `bin/zio-typed`, `bin/grpc-lite-task-interop-{server,client}` | Typed example and `//tests:interop` peers |
| `streaming-soak-peer` | Installs only the regular interop server from the typed peer pair | Native soak peer |
| `install-cpp-e2e-server` | `bin/grpc-lite-cpp-e2e-server`, separate fixture | `//tests:consumers` |
| `install-cpp-interop-protos` | `share/grpc-lite/interop-proto/grpc/testing/{empty,messages,test}.proto` | `//tests:interop` data |
| `gen-proto`, `gen-interop-proto`, `gen-grpcpp` | `.zig-cache/generated/demo.pb.zig`, `.zig-cache/generated-interop/grpc/testing.pb.zig`, cache-managed `generated-grpcpp` service glue | Host `//tools:protoc_gen_zig` and C++ plugin actions; keep generators runnable on the execution platform |
| `coverage-bin` | LLVM test executable `coverage/grpc-lite-tests` | Coverage variant of `//tests:core` |
| `transpile-c` with `-Dtranspile-c=true` | `src/grpc_lite.c`, `include/zig.h`, `src/protoc-gen-grpc_lite_cpp.c` with protobuf; returns before regular SDK installation | `//dist:transpiled_c`, including target-built plugin source |
| `test`, `test-async` | Conditional suites below | `//tests:core` with enumerated executions |

Keep the public Zig surface in `//dist:zig_source` and `//export:check`:
`grpc_lite`, `grpc_lite_async`, `grpc_lite_gperftools`,
`grpc_lite_protobuf`, `grpc_lite_protobuf_async`, `grpc_lite_protobuf_runtime`,
`protobuf_codegen` and `createProtocStep`. Preserve the shared runtime and
vendored `libxev`. Audit both languages of the getting-started, TLS,
streaming, task-based and protobuf guides under `docs/zig/`, and the
getting-started, C ABI and code generation guides under `docs/c-cpp/`
before changing prefix, plugin or root commands.

## Test inventory from the build graph

These are suite and executable names, not individual test counts.

| Selection | Additional executions |
| --- | --- |
| `test` base | Root module tests, `public-api`, `c-api-smoke`, `cpp-c-api-smoke`, `cpp-native-api-test`, `cpp-client-stream-allocation-test`, `grpcpp-facade-test`, `grpcpp-streaming-facade-test` |
| Host OS, CPU architecture and ABI match | `tests/run_streaming_lifecycle.sh`; otherwise `test` omits it and explicit `test-streaming-lifecycle` fails |
| Protobuf | `grpc-lite-cpp-plugin`, `grpcpp-generated-test`, `grpcpp-generated-server-test`, `protobuf-integration`, `protobuf-adapter`, `official-protobuf`, `interop-client-parser`, `benchmark-server-parser`, `benchmark-client` |
| zio | `async_client`, `async_stream`, `async_server`, `async_lifecycle`; add `protobuf-async-client` with protobuf. `test-async` selects this subset and fails without zio |
| Profiling or tcmalloc | `gperftools-integration`; profiling also runs `gperftools-env-test` through `tests/run_gperftools_env_test.sh` |

For peer comparisons retain the case lists **per direction** in
`tests/official/run_unary.sh:31–64,162–308` and `run_tls.sh:10–35`.
They include metadata/status, cancellation, compression, duplex cases and
`rpc_soak`/`channel_soak` with different selections by mode. The HTTP/2
validator `validate_http2_report.py` requires nine named passes and checks
additional cases. The separate `run_http2_edge.sh` list covers padding,
GOAWAY, max streams, no-padding sanity, ping and three resets.

## Callers and migration checks

Keep `mise.toml` and `.mise/tasks/` as the invocation layer. Pass explicit
paths into scripts that build again internally or assume `zig-out`.

| Caller at the reference revision | Replacement and comparison |
| --- | --- |
| `bootstrap`, `prepare-dependencies`, `prepare-network-deps`, `prepare-tls-deps`, `prepare-gperftools` | Source declarations and repository rules; distinguish full recursive preparation from `zig build --fetch=needed`. Audit pins also in `.github/actions/dependencies` and CMake inputs. |
| `build`, `build-release-safe`, `build-gperftools`, `gen-*`, `example-zio-typed` | Assemble the install sets above, run host generation and typed example. Compare default, `-Dprotobuf=false`, `-Dtls=true` and explicit backends separately. |
| `.mise/tasks/check:8–16` | Retain `fmt-check`, `ci-lint`, release version and dependency tests, `test-c-abi` and `test-consumer-cmake-c`. Add export checks before switching. |
| `.mise/tasks/check:17–32`, `test`, `test-release-safe`, `test-async`, `test-tsan`, `test-ubsan`, `test-streaming-lifecycle` | Debug and ReleaseSafe builds, tests and zio subset; package scripts below; x86_64 GNU ReleaseSafe TSan with zio and suppressions, Debug C UBSan. Preserve timeouts and sanitizer environment. |
| `.mise/tasks/check:34–47`, `test-tls*`, `test-gperftools` | mbedTLS ReleaseSafe, OpenSSL Debug/ReleaseSafe/TSan/UBSan; profiling with default allocator, profiling without tcmalloc and tcmalloc alone. |
| `tests/consumer/run_{raw,typed_async}.sh` (`test-consumer`, `test-consumer-async`) | `//tests:consumers` using exported archive and independent Zig builds. Raw Debug/ReleaseSafe, sanitizer builds, TLS linkage/laziness and ReleaseFast profiling; typed tutorial Debug/ReleaseSafe. Keep pinned and system protoc paths. |
| `tests/consumer/run_{abi,cpp}.sh` (`test-c-abi`, `test-consumer-cpp`) | Stage C SDK and full prefix plus C++ server separately. Compare symbols, released-header executable with eager binding, installed headers, generated clients and streaming behavior. |
| `.mise/tasks/check:49–56`, `scripts/interop.sh`, `tests/official/run_{unary,tls}.sh` | `//tests:interop`: grpcurl against echo server, official peers in regular and task modes, staged C++ schemas, IPv6, TLS and mTLS. Preserve `INTEROP_SERVER_MODE=task`. |
| `tests/official/run_{http2,http2_edge}.sh` | TLS-enabled server for framing; client against eight Docker edge cases. Retain edge runner unit tests and update fake `zig-out/bin` layouts in `test_http2_edge_runner.py` and `run_http2_test.sh`. |
| `soak-streaming`, `tests/official/run_streaming_soak.sh` | Run ReleaseSafe native cleartext server with soak arguments. Keep seed, duration and logs. |
| `bench`, `bench-server`, `bench-client`, `bench-all` | ReleaseFast client/server; preserve raw/typed × unary/bidi-ping-pong/bidi-throughput JSON matrix and input parameters. |
| `coverage`, `tools/coverage.sh` | Run kcov over core tests with `src` filter, require nonempty `coverage/cobertura.xml`. |
| `transpile-c`, `package-transpiled-c`, `check-transpiled-c`, `tests/consumer/run_cmake_c.sh` | `tools/transpile_c.sh` selects one CPU and `-j1`, normalizes x86 assembly and tuple identifiers, writes provenance to `manifest.json`. `tools/package_transpiled_c.sh` stages four files, sorts and timestamps the archive. Compare two isolated archives and `.sha256` files, then consume offline without Zig. |

## CI parity

At `5855b9f`, `.github/workflows/ci.yml:425–439` lists ten dependencies of
`Required`. Preserve each job and matrix before switching its inputs.

| Job | Coverage to retain |
| --- | --- |
| `dependencies` | Reusable `dependencies.yml`: parser tests, verified preparation with system protoc, network namespace disabled for a zio + TLS + profiling build, publish `zig-dependencies` |
| `workflow-lint` | Formatting, actionlint and release version checks including mismatch tests |
| `core-test` | Native x64 and ARM64 × Debug and ReleaseSafe; build, test, async and typed example. Debug injects `io_uring_setup` EPERM and checks epoll, then forces epoll; ReleaseSafe runs ABI checks |
| `package-consumer` | x64 raw, typed and C++ consumers, all three generation steps with installed protoc and a separate package directory checked for downloaded protoc |
| `generated-c-bundle`, `generated-c-consumer` | Native x86_64 and ARM64; reproducible builds and corresponding offline container consumers |
| `gperftools`, `sanitizer` | x64 profiling, TSan and UBSan |
| `tls-test` | x64 OpenSSL 4, OpenSSL 3.5 and mbedTLS, each with Debug, ReleaseSafe and both sanitizers |
| `interop` | Both architectures: grpcurl, official insecure, task, HTTP/2 framing and edge reports. ARM64 adds IPv6 cleartext; x64 adds regular and task TLS. Upload per-architecture reports |

Separate workflows: `coverage.yml` uploads to Codecov; `repeated-tests.yml`
defaults to 20 iterations of Debug, ReleaseSafe, TSan and TLS TSan;
`soak.yml` runs streaming soak and excludes unary soak on PRs (update its
path filters for Bazel); `docs.yml` builds and deploys the site. The tag
workflow `release-transpiled-c.yml` calls CI, validates version and provenance,
repackages and consumes both bundles before publication. Rehearse without
pushing a tag. Keep `mise run check` as the pre-push gate.

## Evidence still needed

No full local gate, CI matrix, release rehearsal, benchmark distribution
or clean/warm/edit timing comparison is claimed here. Capture per-case names,
counts, skips with reasons, failures, logs and output checksums by revision,
runner and configuration before declaring parity. Record failures on the
reference separately from migration regressions. Missing results remain
unknown; a workflow definition alone cannot establish a passing baseline.
