# Bazel migration design

Status: **Parallel implementation**, 2026-12-19. Baseline: `5855b9f`.
See [current targets and verification](bazel.md). The labels and paths
below describe the intended implementation. Current commands remain in the
[developer guide](README.md). See [feasibility and experiments](bazel-feasibility.md)
for the measured scope.

## Decision

Bazel owns the repository build. Maintain project dependency pins, module
imports, feature choices and native recipes in Starlark. Use those declarations
to build the project directly and to generate a standalone Zig source package.
Commit the generated package entry points so a Git checkout works before
any maintainer runs Bazel. Keep CMake as the offline generated-C consumer
interface and mise as the contributor command interface.

The success criterion is a maintenance change: adding an import or changing
a native flag using an existing operation requires one authored change.
Generated diffs are reviewable consequences. A new kind of operation can
require work in both adapters. No attempt will be made to translate arbitrary
Starlark or arbitrary `std.Build` programs.

```text
build/defs/{sources,modules,features,native}.bzl
    │
    ├─ configured rules ──► native code, bindings, Zig binaries, SDK, tests
    │                        └─► target-specific generated-C bundles
    └─ unconfigured export ─► formatted Zig entry points and package helpers
                              ├─► source archive ─► isolated Zig consumers
                              └─► explicit update ─► tracked files for Git users
```

The two outputs may share source files, tools and recipes. The configured
rules must build with the tracked Zig entry points removed. The exported
package must build with Bazel, mise and the repository checkout absent.
Keep `.zig-cache`, `zig-pkg`, `bazel-*` convenience links and generated
protobuf files out of both source inputs and release archives.

## What maintainers edit

| Proposed location | Owned data | Checks |
| --- | --- | --- |
| `MODULE.bazel`, lockfile, `.bazelversion` | Bazel modules, extensions and toolchain registrations | Pin Bazel initially to the tested 9.3.3. Require a clean lockfile after CI resolution. |
| `build/defs/sources.bzl` | Package identity, version, allowed paths, dependency names, URLs, archive SHA-256, Zig content hashes, local paths and laziness | Check both hashes, version consistency and vendored paths. |
| `build/defs/modules.bzl` | Public names, root files, imports with aliases, required features and native inputs | Reject duplicate names, missing imports, cycles and enabled imports of disabled modules. |
| `build/defs/features.bzl` | Option types, defaults by caller, implications, conflicts and target constraints | Test accepted and rejected configurations against both adapters. |
| `build/defs/native.bzl` | Build backend, per-target sources, defines, include paths, generated headers, archives, link order and force-link inputs | Compile and run real consumers, including one outside Bazel. |
| `build/rules/`, `build/export/` | Bazel actions and Zig renderer for the supported operations | Fail on unknown operations; test one fixture per operation. |
| `tools/` | Shared build drivers and the [protobuf helper](../tools/protobuf_codegen.zig) | Inputs must be present in `.paths` when used by a Zig consumer. |

Keep one source for each tool version. Initially read the existing Zig,
CMake and Ninja pins from [mise.toml](../mise.toml) during toolchain setup;
fail on a mismatch. A dependency update refreshes the Starlark record and
generated files together. Derive dependency preparation and test fixtures
from these records or the freshly rendered manifest. Remove repeated pin
lists in [consumer setup](../tests/consumer/zig_common.sh). Keep an
independent assertion about which packages a raw build may fetch.

### Example: a conditional import

Represent a feature condition before selecting a target. For example,
`grpc_lite_protobuf` has root `src/protobuf_adapter.zig`, requires `protobuf`,
and imports `grpc_lite` and `protobuf`. The latter refers to the same object
exported as `grpc_lite_protobuf_runtime`. The Bazel adapter creates that
edge only in typed builds. The exporter always emits the branch and resolves
it using the application's options. Never derive the export from `aquery`
or a provider containing only a resolved configuration.

The [prototype graph](bazel-probe/graph.bzl) proves this for four project
modules. Replace its positional tuples and `_bindings` naming convention
with explicit import kinds (module, generated options, translated header)
and references. Model the profiling module with the same primitives.
Keep third-party import mappings and defaults beside their pins. Verify
those mappings against upstream Zig builds when upgrading, especially zio
and libxev. The prototype's hand-copied zio defaults are a drift risk.

## Build and export interfaces

### Bazel targets

| Proposed target | Result |
| --- | --- |
| `//grpc:raw`, `//grpc:typed` | Zig module descriptions consumed by compile rules, with transitive sources, imports and native inputs |
| `//sdk:c`, `//sdk:cpp` | Installed headers, flattened static archive, versioned shared library and C++ support; expose `CcInfo` for Bazel links |
| `//tools:protoc_gen_zig`, `//tools:protoc_gen_grpc_lite_cpp` | Executables built for the execution platform |
| `//dist:zig_source` | Source archive built from fresh exports and the allowlist, independent of selected features |
| `//dist:transpiled_c` | ReleaseSafe cleartext runtime, plugin C source, `zig.h` and manifest for one explicit Linux target |
| `//export:check`, `//export:update` | Read-only comparison and explicit workspace update, respectively |
| `//tests:core`, `//tests:consumers`, `//tests:interop` | Suites with enumerated tests and runtime inputs |

Start with project Starlark rules using declared `zig` actions, as validated
in the probe. Use `ctx.actions.run` and argument vectors in production.
Keep `rules_zig` optional for SDK provisioning or compatible isolated targets;
the [importer's limitations](bazel-feasibility.md#what-survives-module-extraction)
preclude relying on it for package export. A Zig import need not correspond
to a separately compiled archive. Compile each final Zig program with its
module graph; cache native libraries, header translations and generators
separately. Execute tests through test rules, outside compilation actions.

### Zig package

Generate `build.zig`, `build.zig.zon` and any required helper files under a
dedicated package-relative directory such as `tools/zig_package/`. The two
entry points remain at the root. Preserve `.name = .grpc_lite`, fingerprint
`0xa8480adad018cc05`, minimum Zig version, existing source paths and
`vendor/libxev`. Derive version constants and the manifest from one record;
extend the [release check](../tools/check_release_version.py) to compare
the record, rendered manifest, CMake files, documentation and tag.

`bazel run //export:update` is the only proposed workspace writer. Render
to declared outputs, format with pinned Zig, validate the full set, then
replace only managed paths. Report changed paths and obsolete managed files.
`bazel test //export:check` regenerates without using tracked outputs as
generator inputs and compares bytes and the file list. Include negative
tests for a stale helper, a changed import and a missing `.paths` entry.
The archive target uses fresh output even when tracked copies are stale.
Test the Git archive independently to catch omitted tracked files.

Preserve `b.dependency("grpc_lite", ...)`, `dep.module(...)`, the six
[public module names](bazel-feasibility.md#the-zig-consumer-is-the-design-constraint),
`protobuf_codegen` and `createProtocStep` with lazy resolution. Compile the
[documented tutorial](../docs/zig/task-based.md) from its actual build
snippet. Test a user-owned schema with both pinned and system protoc.
Generated message types and typed adapters must share a protobuf runtime.

Treat checkout commands separately. Inventory every named step, installed
artifact and `dep.artifact` user before retiring a step. Preserve documented
root builds including [TLS examples](../docs/zig/tls.md) and package
defaults. Migrate internal test, interop, benchmark and release callers
first. Any removal of a documented command requires an explicit decision,
replacement and documentation update before switching the root files.

### Configuration and native inputs

- Preserve the checkout's protobuf default on and dependency default off.
  Keep zio, grpc-proto and host generators out of raw builds. Preserve
  `io_uring=auto|true|false` including the flag shorthand.
- Keep `tls=true` selecting system OpenSSL by default and explicit backend
  selection enabling TLS. Require compatible headers and libraries from
  one installation. Pin the mbedTLS source and user configuration. Test
  both backends with TLS and mTLS. Do not add TLS to generated-C bundles.
- Reflect `gperftools` and `tcmalloc` defaults and overrides, preserve
  frame pointers and the force-link object. Reject TSan with tcmalloc and
  incompatible sanitizer combinations before compilation.
- Map target, CPU, ABI, optimization, sanitizer and relevant feature values
  to both adapters. Follow [native build flags](../tools/build_native.sh).
  Stage generated include paths before `translate-c`. Select libcpucycles
  implementations per architecture. Never reuse host headers for a target
  without an explicit matching toolchain.
- Share implementation for CMake, Make, archive assembly and C source
  normalization where practical. Keep generators runnable on the execution
  platform. The transpiled plugin source uses the release target instead.

## Reproducibility and CI

Use Bzlmod repository rules for source acquisition. Preserve lazy fetching
for selected builds. Retain a separate full-closure job equivalent to
[dependency preparation](README.md#dependency-downloads) and a network-disabled
build. Verify the downloaded archive and extracted Zig content separately.
Keep the vendored path local. Check a fresh Zig install from the actual
archive URL with an empty package cache as well as offline prepared inputs;
the probe's `--system zig-pkg` alone cannot prove normal resolution.

Pin the execution tools and declare the Zig standard library, sysroot,
native tools and environment inputs. Start with local execution and no
remote cache writes. Compare clean, unchanged and single-edit builds on
identical machines. Record elapsed medians, rerun actions and cache hits.
Verify that editing Zig leaves native actions cached, changing a native
flag invalidates affected inputs, and changing an optional pin does not
fetch it in raw mode. Check outputs across independent roots before
enabling shared caching. Keep real peer, sanitizer, soak and timing-sensitive
checks uncached where execution is required.

Preserve the [Required job](../.github/workflows/ci.yml) and its existing
coverage. Record test names and counts, skipped tests and the reason for
each skip. A green aggregate with missing tests fails parity. Keep
`mise run check` as the pre-push gate throughout. Switch individual tasks
only after their replacements pass. Retain native Linux x86_64 and ARM64
runners; cross compilation cannot validate native execution.

Keep version metadata and Git provenance explicit. Read revision and
cleanliness outside the sandbox and pass them only to packaging. Preserve
the [transpiler's target-specific normalization](../tools/transpile_c.sh).
Run two clean builds with independent output bases and caches, without
remote reuse, and compare archive checksums. Run no-Zig, no-network CMake
consumers and validate static links, shared SONAME and the released-header
[ABI consumer](../tests/consumer/run_abi.sh). Rehearse on a clean commit
without pushing a tag; [tag pushes publish](releasing.md).

## Rollout and rollback

Each row is a reviewable milestone. Advance only after its exit checks
pass. Until the root switch, the current Zig build remains the release
reference. Freeze unrelated feature and pin changes during the final switch.

| Stage | Deliverable | Exit checks |
| --- | --- | --- |
| 0. Baseline | Inventory callers and capture reference outputs at a fixed commit | Map [local checks](../.mise/tasks/check), workflows, coverage, soak, benchmarks, examples and installed files to replacements. Record current failures separately. |
| 1. Parallel build | Root Bazel module, pinned toolchains, declarations, raw and typed targets, export under `bazel-bin` | Run the two real consumers on x86_64 from independent builds. Test raw lazy resolution, identical generated messages and a one-edit propagation test. No root Zig replacement. |
| 2. Package parity | All options, generators and native backends, standalone Zig archive | Native x86_64 and ARM64 Debug/ReleaseSafe, TLS, sanitizers and allocator variants where supported. Exercise Git, path and URL consumers without Bazel; compare failures for invalid options. |
| 3. Repository parity | Core tests, SDK, examples, interop and operational scripts accept explicit Bazel outputs | Compare test inventory, ABI, C/C++ and official peers with the baseline. Run CI in parallel, then require parity. Audit remaining `zig build` calls, including nested shell invocations. |
| 4. Release rehearsal | Target-specific generated-C packaging and reproducibility checks | Both native bundles pass independent builds, version checks and offline CMake consumption. No publication or tag changes. |
| 5. Switch | Replace root Zig files with generated copies and switch remaining tasks in one reversible change | Fresh export check, clean checkout, Git archive, ordinary Zig install, `mise run check`, required CI and release rehearsal all pass. Update contributor docs and command inventory. |
| 6. Cleanup | Remove superseded project build logic and the standalone probe | One validated release cycle, no unmapped callers or unexplained regressions, retained parity tests. |

Before stage 5, revert the affected task mapping and keep its reference job.
At stage 5, revert the switch as a unit, restoring the previous root build,
manifest, helpers and task mappings. Preserve the comparison jobs for
diagnosis. Stop publication on any ABI, dependency, provenance or consumer
failure. Never overwrite an existing release to roll back a build change.

**First implementation slice:** stage 0 and the raw half of stage 1.
Use a clean source snapshot and an isolated build root. Require the existing
raw application to pass through both adapters before migrating typed code.
Do not promote the prototype's shell commands, host paths, duplicated pins
or reduced feature support directly into the default build.
