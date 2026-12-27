# Development

These guides are for contributors and maintainers. Application integration and
runtime contracts live in [user documentation](../docs/index.md).

## Build and validate

Install `protoc` on the host before running the commands below. Mise uses
Bazel for repository builds. Programs and SDK files are under `bazel-bin`
and `bazel-bin/sdk`. Edit the declarations in `build/defs` and regenerate
the Zig package with `mise exec -- bazel run //export:update -- --replace-root`. Verify it
with `mise exec -- bazel test //export:check_tracked`.

```sh
mise install
mise run bootstrap
mise run build
mise run test
mise run check
```

Run `mise run check` before every push. It covers formatting, workflow lint,
Debug/ReleaseSafe builds, package consumers, sanitizers, TLS and interoperability.
See [testing](testing.md) for focused checks and [releasing](releasing.md) for releases.
On shared validation hosts, serialize builds and workloads using the host's configured
validation lock for the whole invocation, for example `flock -x "$VALIDATION_LOCK" mise run check`.

### Dependency downloads

`mise run bootstrap` skips prebuilt `protoc` downloads. Bazel uses `protoc`
from `PATH`. Mise defaults `GRPC_LITE_SYSTEM_PROTOC` to `1` so `mise run check`
and its isolated Zig consumer builds also use the installed compiler.
Set `GRPC_LITE_SYSTEM_PROTOC=0` to test the pinned compiler in Zig builds.
For direct Zig builds outside mise, run `zig build -fsys=protoc`.
Pass the same flag to subsequent builds, for example `zig build test -fsys=protoc`.
This selects the host tool for both Zig and C++ service code generation; other
dependencies are still fetched as needed.

CI, coverage, and soak workflows prepare dependencies before starting their test
jobs. `mise run prepare-dependencies` walks the pinned manifest closure, including
lazy packages and all protoc platforms, downloads archives with bounded retries
for transient network failures, and verifies each package with `zig fetch` on its
extracted contents. Hash mismatches and permanent HTTP errors fail immediately.
The default command verifies all platforms. CI passes `--system-protoc` to omit
the prebuilt compiler distributions. Jobs use `protoc` from `PATH`, installing
Ubuntu's `protobuf-compiler` only when missing. `GRPC_LITE_SYSTEM_PROTOC=1`
selects it for nested Zig builds as well as the top-level build.
Other packages still follow the full manifest closure.

The preparation job checks a fresh build with zio, TLS, and gperftools in a network
namespace without network access, then publishes the verified archives to the
workflow's test jobs. On an exact cache miss, CI restores previous source
archives, revalidates those pinned by the current manifests, and downloads only
missing ones. Obsolete archives and compiled objects are not published.
An upstream outage therefore fails dependency preparation rather than the test
matrix. Tool installation, Go modules, container images, and apt packages still
use their respective download mechanisms.

To reuse the same verified package closure locally:

```sh
mise run bootstrap
export ZIG_GLOBAL_CACHE_DIR="$PWD/.zig-cache/dependencies"
export GRPC_LITE_DEPENDENCY_CACHE="$ZIG_GLOBAL_CACHE_DIR"
mise run test
mise run test-consumer-async
```

`GRPC_LITE_DEPENDENCY_CACHE` also seeds isolated consumers with package archives;
their own lazy dependency resolution, builds, and tests still run independently.

## Documentation ownership

- `docs/` describes current user-facing behavior and is published on the website.
- `development/` contains maintained contributor workflows, excluded from the site.
- `records.md` preserves dated investigations and validation history. Historical pending
  checks are not current project status. Add dated corrections rather than rewriting results.
- `evidence/` preserves measurement artifacts and their provenance. Keep original data
  and checksums intact when reorganizing documentation.

User guides must explain required contracts without requiring readers to consult an
investigation. Link to historical evidence only as optional supporting material.

## Bazel migration

- [Bazel build and verification](bazel.md): run the repository build, export
  a standalone Zig package and test local release bundles.
- [Migration design](bazel-migration.md) and [baseline](bazel-baseline.md):
  build ownership, compatibility, migration gates and rollback.

## Historical records

- [C/C++ validation](c-cpp-validation.md): ABI baseline and generated-C consumer harness.

- [Development baseline archive](records.md): resource accounting
  investigation, streaming-soak measurements, and original execution qualifications.
- [Streaming-soak evidence](evidence/streaming-soak-baseline/README.md)

The October 2026 documentation reorganization moved the evidence bundle without
changing measurement data or reproduction scripts. Only README paths and its entry
in `SHA256SUMS` changed; original artifact hashes remain unchanged.
