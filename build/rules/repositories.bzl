"""Acquisition happens before analysis, never in compiler actions."""

load("//:build/defs/sources.bzl", "SOURCES", "ZIG_VERSION")

def _download(ctx):
    record = ctx.attr
    if record.optional and ctx.getenv("GRPC_LITE_BAZEL_RAW_ONLY") == "1":
        fail("raw build requested optional package " + record.url)
    cache = ctx.getenv("GRPC_LITE_DEPENDENCY_CACHE")
    directory = ctx.path(cache) if cache and cache.startswith("/") else ctx.workspace_root.get_child(cache or ".zig-cache/dependencies")
    local = directory.get_child(record.zig_hash + ".tar.gz")
    url = "file://" + str(local) if local.exists else record.url
    ctx.download(url, "source.tar.gz", sha256 = record.sha256, canonical_id = record.url)
    ctx.file("BUILD.bazel", 'exports_files(["source.tar.gz"])\n')

_archive = repository_rule(
    implementation = _download,
    attrs = {
        "url": attr.string(mandatory = True),
        "zig_hash": attr.string(mandatory = True),
        "sha256": attr.string(mandatory = True),
        "optional": attr.bool(),
    },
)

def _deps(_ctx):
    for key, record in SOURCES.items():
        _archive(
            name = key + "_src",
            url = record.url,
            sha256 = record.sha256,
            zig_hash = record.zig_hash,
            optional = record.optional,
        )

dependencies = module_extension(implementation = _deps)

def _find_tool(ctx, name):
    tool = ctx.which(name)
    if not tool or tool.realpath.basename != "mise":
        return tool

    # A shim directory on the action PATH also intercepts unrelated commands
    # like python3, which can reactivate a different Zig inside the sandbox.
    candidates = ctx.execute(["/bin/bash", "-c", 'type -aP "$1"', "bash", name])
    for path in candidates.stdout.splitlines():
        candidate = ctx.path(path)
        if candidate.realpath.basename != "mise":
            return candidate
    return None

def _local_tools(ctx):
    if ctx.os.name != "linux" or ctx.os.arch not in ["amd64", "x86_64", "aarch64", "arm64"]:
        fail("The Bazel build currently requires Linux x86_64 or ARM64")
    pins = {}
    for line in ctx.read(ctx.attr.versions).splitlines():
        key, _, value = line.partition(" = ")
        if key in ["zig", "cmake", "ninja"]:
            pins[key] = value.strip('"')
    if pins["zig"] != ZIG_VERSION:
        fail("Update the Zig package minimum and toolchain together")
    paths = []
    versions = {}
    # A version string can survive an in-place toolchain replacement.
    binaries = []
    for key in ["zig", "cmake", "ninja", "protoc"]:
        tool = _find_tool(ctx, key)
        if not tool:
            if key == "protoc":
                continue
            fail("missing %s; run mise install and build with mise exec -- bazel" % key)
        ctx.watch(tool.realpath)
        binaries.append(str(tool.realpath))
        check = ctx.execute([tool, "version" if key == "zig" else "--version"])
        version = check.stdout.splitlines()[0].split(" ")[-1] if not check.return_code else ""
        if key in pins and version != pins[key]:
            fail("%s requires %s, got %s at %s; use mise exec -- bazel" % (key, pins[key], version, tool))
        versions[key] = version
        paths.append(str(tool.dirname))
    for path in ["/usr/bin/cc", "/usr/bin/ld", "/usr/include/stdio.h", "/usr/include/features.h", "/var/lib/dpkg/status"]:
        file = ctx.path(path)
        ctx.watch(file)
        if file.exists:
            binaries.append(str(file))
    versions["host"] = _fingerprint(ctx, binaries)
    ssl = {}
    pkg_config = ctx.which("pkg-config")
    if pkg_config:
        for key, option in [("version", "--modversion"), ("include", "--variable=includedir"), ("lib", "--variable=libdir")]:
            result = ctx.execute([pkg_config, option, "libssl"], environment = {"PKG_CONFIG_PATH": ctx.getenv("PKG_CONFIG_PATH", "")})
            if result.return_code == 0:
                ssl[key] = result.stdout.strip()
        if ssl.get("lib") and ssl.get("include"):
            files = []
            for path in [ssl["lib"] + "/libssl.so", ssl["lib"] + "/libcrypto.so", ssl["include"] + "/openssl/ssl.h"]:
                file = ctx.path(path)
                ctx.watch(file)
                if file.exists:
                    files.append(path)
            if files:
                ssl["fingerprint"] = _fingerprint(ctx, files)
    ctx.file("BUILD.bazel", "")
    ctx.file("openssl.bzl", "OPENSSL = %r\n" % ssl)
    ctx.file("tools.bzl", "ARCH = %r\nTOOLS_PATH = %r\nVERSIONS = %r\n" % (
        "aarch64" if ctx.os.arch in ["aarch64", "arm64"] else "x86_64",
        ":".join(paths + ["/usr/bin", "/bin"]),
        versions,
    ))

def _fingerprint(ctx, files):
    result = ctx.execute(["/usr/bin/sha256sum"] + files)
    if result.return_code:
        fail(result.stderr)
    return result.stdout.strip()

local_tools = repository_rule(
    implementation = _local_tools,
    configure = True,
    attrs = {"versions": attr.label(default = "//:mise.toml")},
)
