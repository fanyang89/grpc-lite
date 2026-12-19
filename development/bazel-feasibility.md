# Bazel feasibility for grpc-lite

See the [migration design](bazel-migration.md) for the proposed production
architecture and rollout. The experiments below remain isolated.

**Design goal:** Bazel owns the repository build and dependency selection.
Export a Zig source package from those declarations. Existing consumers
should still use `zig build` without Bazel, including from a Git checkout.

## Current result: real grpc-lite consumers

Run from the repository root with Bazel 9.3.3, Zig 0.17.0, system `protoc`,
CMake, Ninja, GNU tar and the standard Linux build tools available:

```sh
mise exec -- bash development/bazel-probe/run.sh grpc
```

The [runner](bazel-probe/run.sh) copies selected project sources into a
temporary Bazel workspace without the root `build.zig` or `build.zig.zon`.
It deletes that workspace, including the experimental package, on exit.
The [test harness](bazel-probe/grpc.sh) runs both builds of each program:

| Application | Bazel executable | Zig consumer of `//:grpc_source` |
| --- | --- | --- |
| [Raw public API](../tests/consumer/raw/src/main.zig) | Passed | Passed |
| [Typed zio example](../examples/zio_typed.zig) | Passed | Passed using the [tutorial build script](../docs/zig/task-based.md) |

- [graph.bzl](bazel-probe/graph.bzl) declares the roots and imports of
  `grpc_lite`, `grpc_lite_async`, `grpc_lite_protobuf` and
  `grpc_lite_protobuf_async`. Bazel passes those edges to `zig build-exe`.
  The [exporter](bazel-probe/export.bzl) renders them as `std.Build`
  modules. [Native recipes](bazel-probe/recipe.bzl) supply c-ares,
  nghttp2 and libcpucycles to both paths. The raw stage forbids optional
  repositories and provides no protobuf or zio sources to the consumer.
- The [archive target](bazel-probe/BUILD.bazel) packages the generated
  files, sources, native helper, vendored libxev and protobuf build helper.
  Both stages used the same byte-identical archive. This comparison can
  reuse a Bazel cache entry; independent release reproducibility is untested.
- Zig runs with Bazel removed from `PATH`, using a relative `--system zig-pkg`
  populated from verified sources and the Zig-filtered package. An absolute
  package directory failed on the vendored libxev path in this setup.
  The typed consumer also needs `-fsys=protoc`. Each path compiles the
  protobuf plugin, generates `demo.pb.zig` from `echo.proto` and runs unary,
  server streaming, client streaming and duplex RPCs. `cmp` confirmed
  identical generated sources.

**Scope:** Linux x86_64 Debug, native cleartext only. The probe uses host
tools, a fixed CPU implementation list and local dependency archives. It
does not test online installation or the default downloaded `protoc`.
Third-party module roots, [zio defaults](bazel-probe/zio_options.zig)
and host plugin invocation in the direct Bazel path still mirror upstream
build logic. The generated [entry point](bazel-probe/grpc.zig.in) rejects
unsupported TLS, profiling and sanitizer requests. The prototype archive
is for testing only; the production build and published package are unchanged.

## Bazel as the source of truth

```text
Starlark package declarations (all supported options and conditional edges)
  ├── configured Bazel targets → native libraries, Zig compilation, tests, SDK
  └── package export rule      → build.zig + build.zig.zon → Zig application
```

Use the same inputs in two places. A project macro instantiates native
targets and passes the original declarations to an export rule. Preserve
conditions such as `protobuf`, `tls-backend`, `target` and `tcmalloc`
before resolving them for the current Bazel build. For example, a Linux
x86_64 cleartext build must still export the ARM64 CPU source selection and
the optional mbedTLS branch. Inspecting only the selected actions loses
those alternatives. Generating Zig files fits Bazel's [evaluation model](https://bazel.build/versions/9.2.0/extending/concepts#evaluation-model):
they are outputs for another build, never inputs to Bazel analysis.

| Maintain once | Bazel uses | Zig export uses |
| --- | --- | --- |
| Dependency records in `.bzl` | [Repository rule](https://bazel.build/versions/9.1.0/external/repo) or module extension | URL, Zig package hash, lazy flag or vendored path in `.zon` |
| Module roots, aliases, conditional imports | Zig compile targets | `addModule` and `addImport` |
| Option types, defaults and constraints | Build settings and validation | `b.option` and generated options modules |
| Native library recipes, headers and target conditions | Native actions with declared inputs | `LazyPath`, include and link operations |
| Shared [native script](../tools/build_native.sh) and codegen tools | Declared execution tools | Source package helpers run on the consumer host |

Keep archive checksums and Zig content hashes distinct. Reuse the
[verifier](../tools/prepare_dependencies.py) for the latter. Keep package
identity, fingerprint and `.paths` stable. Generate a small adapter for
`std.Build` operations and retain [the consumer codegen API](../tools/protobuf_codegen.zig).
Project-specific choices belong in declarations. A new dependency or feature
using existing operations should require no change to the Zig renderer.
Reject unhandled operations instead of silently dropping them.

Generate both files under `bazel-bin`, format with the pinned Zig, then
use an explicit update command to refresh tracked copies for Git users.
Compare fresh outputs with tracked files in CI. Verify that a Bazel build
of the library works with both tracked files removed, and that consumers
of the generated package work without Bazel. Keep repository-only tests,
benchmarks and release targets out of the export.

### Export experiment (2026-12-19)

A temporary Bazel 9.3.3 Starlark rule used `ctx.actions.expand_template`
to write `export/build.zig` and `export/build.zig.zon`. A one-time setup
extracted pins and a template from `5855b9f`. The export rule consumed
Starlark records for the ten dependencies and four source modules (raw,
async, typed and typed async). It emitted both feature branches in one
invocation. The protobuf runtime alias and profiling module stayed in the
template. After `zig fmt`, both files went into a source archive together
with the original sources and tools.

On Linux x86_64, Zig 0.17.0 Debug, with Bazel absent from `PATH`, the
unchanged [raw consumer](../tests/consumer/raw/build.zig) and
[typed tutorial](../docs/zig/task-based.md) built and ran from that archive.
The typed test used system `protoc`, generated the user's messages and ran
unary and all streaming modes. Both reused a populated package cache.

**Limit:** the template was 471 lines for a 483-line formatted script.
This demonstrates export compatibility only. The follow-up below tests
two native dependencies independently of that full-package template.

### Reproducible experiment: required c-ares and optional mbedTLS

Run `mise exec -- bash development/bazel-probe/run.sh` from the repository
root. Bazel must already be on `PATH` (tested with 9.3.3). The
[runner](bazel-probe/run.sh) uses an isolated temporary workspace and Zig
cache. It can reuse the original archive from `mise run prepare-dependencies`
via Bazel's `--distdir`. Otherwise the [repository rule](bazel-probe/source.bzl)
downloads it. Bazel checks the archive SHA-256. The runner checks the
extracted source with `zig fetch`, following the [project verifier](../tools/prepare_dependencies.py).
The observed runs used local archives. They did not exercise a fresh
network download by either consumer.

- [recipe.bzl](bazel-probe/recipe.bzl) records the URL, hashes, optional
  flag, build arguments, include directories, binding header, archive and
  system libraries. The same key names the dependency and its Zig import.
  Both builds use [compile.sh](bazel-probe/compile.sh) for CMake (c-ares)
  and Make (mbedTLS's `libmbedcrypto.a`).
- [Bazel macros](bazel-probe/native.bzl) create separate archive and
  `translate-c` outputs per library. The [selected target](bazel-probe/BUILD.bazel)
  invokes `zig build-exe`, links its inputs and executes the probe. This path
  never runs `zig build` or reads the generated Zig build files.
- The [export rule](bazel-probe/export.bzl) writes `build.zig`,
  `native.zig` and `build.zig.zon`. The [Zig template](bazel-probe/build.zig.in)
  loops over library records, emits the binding headers and registers
  optional imports only when enabled. With Bazel off `PATH`, an independent
  [Zig application](bazel-probe/consumer/build.zig) loads the generated
  package by path and compiles the same probe through `b.dependency`.

Both binaries call [`ares_threadsafety()` and, when enabled,
`mbedtls_version_get_number()`](bazel-probe/root.zig). Linux x86_64
Debug, Zig 0.17.0:

| Configuration | Bazel binary | Zig consumer |
| --- | --- | --- |
| Plain | Threads on, version 0 | Threads on, version 0 |
| With mbedTLS | Threads on, `0x03060600` | Threads on, `0x03060600` |
| Plain after changing only `CARES_THREADS` in the recipe | Threads off, version 0 | Threads off, version 0 |

The first plain run forbids optional repository access and checks the
fresh Zig cache and package directory for mbedTLS. The enabled run checks
byte equality of both exported files against the plain export. The last
run reuses the populated cache. Plain consumers are checked for the
absence of the mbedTLS version symbol.

This standalone prototype covers native dependency selection and linkage.
It uses host tools and checks the crypto archive's version only. TLS
handshakes, release builds and cross
compilation remain untested. Never disable c-ares threading in grpc-lite itself
based on this probe.

## Earlier alternative: Bazel invoking Zig

### Experiment: two Bazel actions, one Zig implementation

In a temporary copy of `5855b9f`, a small change at `NativeDependencies`
in [build.zig](../build.zig) exposed two paths through the same code:

```text
Zig application -> b.dependency -> addNativeDependencies -> Zig modules

Bazel //:native -> zig build stage-native -> addNativeDependencies
                 -> archives + generated headers
Bazel //:sdk    -> zig build install-c-sdk -Dnative-prefix=prepared
                 -> same Zig modules, bindings and packaging
```

The first action took the build files, `tools`, `vendor` and dependency
archive. It staged `libnghttp2.a`, `libcares.a`, `nghttp2/nghttp2ver.h`,
`ares_build.h` and `ares_config.h`. The second also took `src`, `include`
and the staged output. It used the original package sources for public
headers. Bazel passed identical `--system zig-pkg -Dprotobuf=false -j4`
flags to both. The [ABI check](../tools/check_c_abi.py) and
[old-header consumer](../tests/consumer/abi/consumer.c) passed against
the resulting shared library before the source edit.

Linux x86_64, Zig 0.17.0 Debug, Bazel 9.3.3 `linux-sandbox`. Each edit
changed the user-agent string in [src/version.zig](../src/version.zig).
Times in seconds; unchanged runs are medians of three client wall times.
Other cells are single observations; Bazel includes packing the SDK.

| Build | Clean | Unchanged | Zig edit |
| --- | ---: | ---: | ---: |
| Direct Zig, normal cache lifetime | 106.51 | 0.038 | 1.25 |
| Split, fresh Zig caches per action | 166.32 | 0.060 | 91.35 |
| Split, persistent Zig global cache for SDK | — | — | 2.12 |
| Unsplit, persistent Zig global and local caches | — | — | 11.12 |

With private caches the edit reran only `//:sdk`, but `translate-c`
invocations still took up to 31 s each in parallel. With a warm global
cache those took 8–14 ms. The unsplit wrapper reran both CMake builds
despite persistent directories. These are local diagnostics, not CI
projections. The persistent variants used a dedicated writable directory
via `--sandbox_writable_path`; they depend on state outside the action.
Keep that optimization local until clean versus warm output parity,
concurrent writers and toolchain changes have been tested. No remote
execution or shared action cache was tested.

**Scope:** These measurements apply to wrappers only. In this approach
Zig owns both export and import of the directory layout;
Bazel can pass the directory through without enumerating the libraries.
Use a single configuration for producer and consumer and reject mismatched
target, CPU, ABI, optimization, sanitizer, dependency or toolchain inputs.
The probe covered cleartext only. Extend the contract before using it with
mbedTLS or gperftools, including the force-link object. Never silently
fall back to a different configuration.

## The Zig consumer is the design constraint

The [raw consumer](../tests/consumer/raw/build.zig) needs this interface:

```zig
const grpc = b.dependency("grpc_lite", .{
    .target = target,
    .optimize = optimize,
    .protobuf = false,
});
exe.root_module.addImport("grpc_lite", grpc.module("grpc_lite"));
exe.root_module.addImport("grpc_lite_async", grpc.module("grpc_lite_async"));
```

In Zig 0.17.0 `std.Build.Dependency.module` looks up `d.builder.modules`
during configuration (`lib/std/Build.zig:1874` in the pinned SDK).
`b.addModule` registers that object. A Bazel-built `libgrpc_lite.a` can
satisfy a linker input but cannot populate that module table. A build step
can produce files for an already registered module through `LazyPath`;
the module names, imports and options must already be available.

Preserve these three parts of [the package build](../build.zig):

1. **Configuration.** Keep target, optimization, transport, TLS backend,
   profiling, allocator and sanitizer options. Preserve lazy optional
   dependencies and the package default `.protobuf = false`.
2. **Modules.** Register `grpc_lite`, `grpc_lite_async`, optional
   `grpc_lite_gperftools`, `grpc_lite_protobuf`, `grpc_lite_protobuf_async`
   and `grpc_lite_protobuf_runtime`. Share the same raw module across
   adapters and the same protobuf runtime across adapters and generated
   messages. Keep native archives, generated headers, bindings, imports
   and system link flags attached to the appropriate Zig modules.
3. **Build-time API.** The [typed tutorial](../docs/zig/task-based.md)
   imports the package build script itself. Keep `pub const protobuf_codegen`
   and `pub fn createProtocStep` at the root. The consumer supplies its
   own schemas and output path. Preserve lazy resolution (`orelse return`),
   pinned and system `protoc`, and the [host plugin](../tools/protobuf_codegen.zig).

### Source package experiment

In a temporary copy of `5855b9f`, reducing the 1,368-line `build.zig` to
503 lines retained the public modules, native dependency helpers and
consumer code generation. The probe omitted repository tests, examples,
SDK installation, transpilation and interop generation. It used the
original manifest, sources and helper scripts. Both consumers loaded the
modified source archive by URL and hash with Bazel absent from `PATH`.

- Zig 0.17.0 Debug on Linux x86_64: the unmodified raw consumer passed
  unary, async, streaming, ownership and rejection checks.
- The documented typed build generated `demo.pb.zig` from the consumer's
  `echo.proto` and ran unary and all streaming modes using system `protoc`.
- Both runs reused a populated Zig cache. A separate raw `zig build
  --fetch=needed` with only the five base dependency archives in the global
  cache resolved grpc-lite and those packages without protobuf.

This tests the split at the package boundary. The reduced script was
experimental; it did not validate the full feature matrix or release process.

### Ownership and drift

Keep the package logic in version control so a Git dependency works before
any release job runs. If it moves into another file or directory, include
it in [`.paths`](../build.zig.zon). Keep the root entry point and public
helpers stable. Extract repository-only tests, examples, benchmarks, C++
interop and distribution steps separately. Move those steps individually
once their replacements pass. Check for users of named steps and installed
artifacts before removing any.

When Bazel compiles native dependencies separately, share the pinned
sources and [native build script](../tools/build_native.sh). Define the
exchange in terms of target-specific archives, include directories and
generated headers. Keep the existing source build as the default for Zig
consumers. Avoid a hard dependency on `bazel-bin`, recursive Bazel calls
from a package build, or a release-only generated `build.zig` that leaves
Git users without an entry point.

Gate changes on [raw](../tests/consumer/run_raw.sh) and
[typed](../tests/consumer/run_typed_async.sh) builds with Bazel absent
from `PATH`. Also test a checkout path and the actual published archive:
the current [test helper](../tests/consumer/zig_common.sh) assembles its
own archive. Confirm raw builds never fetch protobuf, and check generated
code using a schema owned by the consumer.

## Secondary experiment: C SDK wrapper

On Linux x86_64, a temporary checkout of `5855b9f` used Bazel 9.3.3 with
`--ignore_all_rc_files build --spawn_strategy=sandboxed --jobs=4 //:sdk`.
One `genrule` took the two Zig build files, `src`, `vendor`, `tools`,
`include` and an archive of extracted packages as inputs. It used host
installations of Zig 0.17.0, CMake 4.3.4 and Ninja 1.13.2 on `PATH`:

```sh
export ZIG_GLOBAL_CACHE_DIR="$PWD/global"
tar xf closure.tar
zig build install-c-sdk --system zig-pkg -Dprotobuf=false -j4
tar cf sdk.tar -C zig-out include lib
```

The archive contained hash-named `zig-pkg` directories for nghttp2, c-ares,
libcpucycles, nanozlog and zeit. Omitting zeit failed during nanozlog
resolution. `--system` disables package fetching and enables system
integrations; reassess that choice before enabling protobuf.

- Bazel reported one `linux-sandbox` action and 105.123 s elapsed. An
  unchanged repeat took 0.054 s with no sandbox action. This measures
  whole-action reuse only. See the separate split experiment for a baseline.
- Outside Bazel, the [ABI checker](../tools/check_c_abi.py) confirmed 56
  exports and 10 structures against ABI 1.6. The [released-header
  consumer](../tests/consumer/abi/consumer.c) passed IPv4 and IPv6 unary
  and streaming tests with both the shared library and static archive.
  The Debug static link with `cc -pthread` and `-ldl -lrt -lm` required
  `-lubsan` for libcpucycles symbols. Check ReleaseSafe separately.
- The experiment used host tools and a plain tar with timestamps. It did
  not establish hermeticity, reproducibility, remote cache correctness,
  native `rules_zig` compilation or parity with the [CI matrix](../.github/workflows/ci.yml).

## Migration criteria

1. Declare toolchains and derive the complete package set from the
   [verified archives](../tools/prepare_dependencies.py). Expose individual
   headers and libraries to Bazel C/C++ consumers. Run the [ABI checks](../tests/consumer/run_abi.sh)
   and [C++ tests](../tests/consumer/run_cpp.sh) against those outputs.
2. Compare the same SDK configuration under Zig and Bazel on clean builds,
   unchanged repeats, single Zig edits and header edits. Record median
   elapsed time and rerun actions. A single wrapper with a private cache
   discards intermediate C builds on each input change. Split out C builds
   only if their measured cost warrants it. Preserve [native flags](../tools/build_native.sh)
   and generate `ares_build.h` before `translate-c`.
3. Before changing the default, verify [isolated Zig consumers](../tests/consumer/run_raw.sh)
   with protobuf off by default, host code generators, TLS, sanitizers, zio,
   allocator variants and [interop](../.mise/tasks/check). Run [release checks](releasing.md)
   on native x86_64 and ARM64 with explicit revision metadata and independent
   caches so both packaging runs execute. Retain the existing entry points
   if the pilot shows no integration or build-time benefit.

## Upstream support as of 2026-12-19

`rules_zig` 0.18.0 can select the project's Zig 0.17.0 compiler. Two separate
integration gaps remain: its native rules do not run the root `zig build`
graph, and its experimental package importer rejects the vendored `libxev`
path. The following assessment is based on upstream sources.

### Rules and SDK versions

The [Bazel Central Registry metadata](https://bcr.bazel.build/modules/rules_zig/metadata.json)
lists 0.18.0. Its [source record](https://bcr.bazel.build/modules/rules_zig/0.18.0/source.json)
pins the HermeticBuild release archive. The [BCR presubmit matrix](https://github.com/bazelbuild/bazel-central-registry/blob/main/modules/rules_zig/0.18.0/presubmit.yml)
specifies Bazel 8.x and 9.x on Ubuntu 22.04 and macOS, including the upstream
example workspace. This establishes the intended coverage of the ruleset;
grpc-lite and Windows are outside that matrix.

[mise.toml](../mise.toml) pins Zig 0.17.0 and
[build.zig.zon](../build.zig.zon) declares the same minimum. The
[SDK index](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/zig/private/versions.json)
includes both 0.17.0 and 0.17.1, including Linux x86_64 and aarch64 binaries.
The [Bzlmod extension](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/docs/extensions.md)
defaults to the latest registered version unless the root selects a default.
The relevant declarations for the current pin are:

```starlark
bazel_dep(name = "rules_zig", version = "0.18.0")
zig = use_extension("@rules_zig//zig:extensions.bzl", "zig")
zig.toolchain(zig_version = "0.17.0", default = True)
```

The [published module](https://github.com/bazelbuild/bazel-central-registry/blob/main/modules/rules_zig/0.18.0/MODULE.bazel)
registers the SDK and target toolchains. The optional
[Clang code generation and cross-language ThinLTO paths](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/README.md#cc-toolchain-code-generation)
require at least Zig 0.17.1; ThinLTO also requires Bazel 9 and a compatible
Clang toolchain. These constraints apply to those modes.

### Build graph and package resolution

The [public rules](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/docs/rules.md)
model modules, `zig build-exe`, `zig build-lib`, C translation and `zig test`.
They expose no general `zig_build` rule for executing arbitrary root
[build.zig](../build.zig) steps. Native targets would need explicit producers
for generated sources, configured C libraries and packaged archives. A custom
action could invoke `zig build` with declared tools, inputs and outputs;
Bazel would track that invocation as a unit. Internal Zig steps would remain
invisible to Bazel's [sandbox and action dependency tracking](https://bazel.build/docs/sandboxing).

The experimental [zig_packages extension](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/docs/packages.md)
reads manifests and exposes dependencies through `@zig_deps`. Its
[repository rule](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/zig/private/repo/zig_package.bzl)
can configure a dependency's `build.zig` to extract public modules and emit
`zig_library` targets. This explains why it can read some build scripts
without reproducing the project's install, code generation or test steps.

**Direct import of this manifest is blocked.** The
[extension implementation](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/zig/private/bzlmod/zig_packages.bzl#L68-L95)
explicitly fails on path dependencies at the root and inside fetched
packages. The [root manifest](../build.zig.zon) has
`.libxev = .{ .path = "vendor/libxev" }`. Adding a Bazel target for that
directory alone would still leave the rejected entry in `from_file` input.

### What survives module extraction

For fetched dependencies the [configurer](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/zig/private/packages/configurer.zig#L26-L60)
runs configuration without executing build steps. The
[graph traversal](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/zig/private/packages/module_graph.zig#L25-L105)
follows imports from `b.addModule` roots, including reachable anonymous
modules. The [renderer](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/zig/private/repo/zig_package.bzl#L62-L104)
emits source paths, dependency labels and import aliases. Three omissions
matter even if local path support is added:

- `addOptions` registers an import backed by a [generated file](https://codeberg.org/ziglang/zig/src/tag/0.17.0/lib/std/Build/Step/Options.zig#L479-L489).
  A `.generated` root becomes `null` in the manifest. The import edge
  alone cannot produce `grpc_lite_options` or generated C bindings.
- The manifest omits `addObjectFile`, C sources, compiler flags, includes,
  macros and link settings. The native archives and their producers in
  `addNativeDependencies` would need separate rules.
- The [host configuration](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/zig/private/packages/module_graph.zig#L117-L129)
  does not pass the Bazel target or project `-D` options. A graph extracted
  once cannot be assumed to describe every TLS or profiling configuration.

The [extension](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/zig/private/bzlmod/zig_packages.bzl#L48-L121)
imports dependencies of the local manifest, leaving the workspace's own
targets to the author.

### Dependency and compiler caches

- **Project downloads.** [mise.toml](../mise.toml) sets `ZIG_GLOBAL_CACHE_DIR`
  to `.zig-cache/dependencies`. The [CI preparation workflow](README.md#dependency-downloads)
  verifies extracted package hashes, covers lazy dependencies, checks an
  offline build and publishes source archives. `zig build --fetch=needed`
  alone covers the selected configuration.
- **Repository downloads.** The [resolver](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/zig/private/packages/resolver.zig)
  invokes `zig fetch` and compares the resulting Zig package hash. The
  [repository rule](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/zig/private/repo/zig_package.bzl#L109-L133)
  also invokes Zig directly. Bazel's [repository cache](https://bazel.build/docs/build#the-repository-cache)
  handles Bazel downloads. Warming it alone gives no guarantee that these
  subprocesses can resolve packages offline.
- **Compiler intermediates.** [Upstream cache settings](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/README.md#zig-cache)
  default to `/tmp/zig-cache` on Linux. Shared persistence requires sandbox
  configuration. For ordinary target compilation with a hermetic 0.17.x SDK
  on POSIX, an optional worker keeps private caches across actions. Direct
  actions, including building the worker, still use the direct cache settings.
  Neither mechanism establishes offline dependency coverage for a custom
  `zig build` action.

### C and C++ interoperability

[`zig_c_library`](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/docs/rules.md#zig_c_library)
translates a C header into a Zig module. The native implementation must be
compiled and linked separately. For the OpenSSL branch in
[build.zig](../build.zig), translating `src/openssl.h` still requires the
matching headers, compile definitions and target libraries. The rules also
support embedded C sources and explicit libc/libc++ dependencies.

[`zig_static_library`](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/docs/rules.md#zig_static_library)
produces an archive and propagates native link dependencies through `CcInfo`
for the final C/C++ link. `compiler_runtime = "include"` bundles the Zig
compiler runtime. A downstream Bazel link can therefore succeed while a
consumer given just the archive lacks transitive libraries. The existing
archive packaging and [consumer checks](testing.md) remain separate evidence
for distribution outside Bazel.

### Tests and cross-platform execution

[`zig_test`](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/docs/rules.md#zig_test)
exposes a Zig test executable to `bazel test`, with `data`, environment and
custom test runner attributes. The [project test graph](../build.zig) also
runs separate C and C++ executables. The [mise tasks](../mise.toml) add
ReleaseSafe, sanitizer settings, TLS, async tests and interop peers. Each
requires explicit coverage. The [Bazel test contract](https://bazel.build/reference/test-encyclopedia)
places runtime inputs in runfiles and provides `TEST_TMPDIR` for scratch
files. Bazel can skip incompatible tests under `//...`, so the executed
target list matters when checking parity.

[Bazel platforms](https://bazel.build/extending/platforms) distinguish the
host running Bazel, the execution platform running tools such as `protoc`,
and the target running grpc-lite. The [Zig target definitions](https://github.com/hermeticbuild/rules_zig/blob/v0.18.0/zig/target/BUILD.bazel)
include `x86_64-linux-gnu.2.17`, `aarch64-linux-gnu.2.17` and musl variants.
`--platforms` selects target constraints. C/C++ toolchains, headers and
libraries must agree on the ABI, and tests need a compatible executor or
emulation. These definitions alone do not validate the [native Linux release
jobs](releasing.md) or produce the project's transpiled-C bundles.
