"""Render a standalone Zig dependency from the unconfigured declarations."""

load("@grpc_tools//:tools.bzl", "TOOLS_PATH")
load("//:build/defs/features.bzl", "CONFLICTS", "IO_MODES", "OPTIMIZATIONS", "SYSTEM_LINKS", "TLS_BACKENDS")
load("//:build/defs/modules.bzl", "MODULES", "validate_modules")
load("//:build/defs/native.bzl", "CYCLES", "CYCLES_FLAGS", "NATIVE")
load("//:build/defs/sources.bzl", "PACKAGE_PATHS", "SOURCES", "VERSION", "ZIG_VERSION")
load("//:build/defs/targets.bzl", "programs", "sdk_tests")

_ENTRIES = ["build.zig", "build.zig.zon"]
_HELPERS = "tools/zig_package/**"

def _quoted(items):
    return ", ".join([json.encode(item) for item in items])

def _manifest():
    deps = ['.libxev = .{ .path = "vendor/libxev" },']
    for name, src in SOURCES.items():
        if name == "zeit":  # Owned transitively by nanozlog.
            continue
        deps.append(".%s = .{\n.url = %s,\n.hash = %s,\n%s}," % (
            name,
            json.encode(src.url),
            json.encode(src.zig_hash),
            ".lazy = true,\n" if src.optional else "",
        ))
    return """.{
    .name = .grpc_lite,
    .version = %s,
    .minimum_zig_version = %s,
    .fingerprint = 0xa8480adad018cc05,
    .dependencies = .{
        %s
    },
    .paths = .{ %s, },
}
""" % (json.encode(VERSION), json.encode(ZIG_VERSION), "\n".join(deps), _quoted(PACKAGE_PATHS))

def _modules(feature):
    statements = []
    for name, mod in MODULES.items():
        if mod.feature == feature:
            statements.append("const %s = cfg.module(%s, %s);" % (name, json.encode(name), json.encode(mod.root)))
            for dep in mod.imports:
                statements.append("%s.addImport(%s, %s);" % (name, json.encode(dep), dep))
    return "\n".join(statements)

def _native(name):
    recipe = NATIVE[name]
    fields = [".%s = %s," % (field, json.encode(getattr(recipe, field))) for field in [
        "binding",
        "header",
        "include",
        "generated",
        "archive",
    ]]
    dep = 'b.dependency("%s", .{})' % name
    if SOURCES[name].optional:
        dep = 'b.lazyDependency("%s", .{}) orelse return' % name
    return 'cfg.native("%s", %s, grpc_lite, %s, .{\n%s\n});' % (
        name,
        dep,
        "profiling" if name == "gperftools" else "grpc_lite",
        "\n".join(fields),
    )

def _render(ctx):
    validate_modules()
    for p in programs():
        for name in p.imports:
            if name not in MODULES and name not in ["demo_proto", "grpc_testing", "zio"]:
                fail("%s: unknown checkout import %s" % (p.label, name))
    checks = {"tsan": "thread == true", "ubsan": "ubsan == true", "tcmalloc": "tcmalloc"}
    out = ctx.label.name + "/"
    template = ctx.actions.declare_file(out + "unformatted/build.zig")
    manifest = ctx.actions.declare_file(out + "unformatted/build.zig.zon")
    ctx.actions.write(manifest, _manifest())
    ctx.actions.expand_template(
        template = ctx.file.template,
        output = template,
        substitutions = {
            "@PROGRAMS@": "\n".join([
                ".{ .name = %s, .source = %s, .imports = &.{%s}, .test_name = %s, .run = %s, .install = %s }," % (
                    json.encode(p.label), json.encode(p.source), _quoted(p.imports),
                    json.encode(p.test), json.encode(p.run), json.encode(p.install),
                )
                for p in programs()
            ]),
            "@SDK_TESTS@": "\n".join([
                ".{ .name = %s, .source = %s, .flags = &.{%s}, .generated = %s, .stub = %s }," % (
                    json.encode(t.name), json.encode(t.source),
                    _quoted(["-std=c11" if t.source.endswith(".c") else "-std=c++17"] + t.copts + ["-Wall", "-Wextra", "-Werror"]),
                    json.encode(t.generated), json.encode(t.stub),
                )
                for t in sdk_tests()
            ]),
            "@CMAKE_MODES@": ", ".join([".%s => %s" % (mode, json.encode(build_type)) for mode, build_type in OPTIMIZATIONS.values()]),
            "@IO_MODES@": ", ".join(IO_MODES),
            "@IO_DEFAULT@": IO_MODES[0],
            "@TLS_BACKENDS@": ", ".join(TLS_BACKENDS),
            "@CONFLICTS@": "\n".join([
                "if (%s and %s) @panic(%s);" % (checks[left], checks[right], json.encode(message))
                for left, right, message in CONFLICTS
            ]),
            "@RAW_MODULES@": _modules("raw"),
            "@TYPED_MODULES@": _modules("typed"),
            "@SYSTEM_LINKS@": "\n".join(['grpc_lite.linkSystemLibrary("%s", .{});' % lib for lib in SYSTEM_LINKS]),
            "@BASE_NATIVE@": "\n".join([_native(name) for name in NATIVE if name not in ["mbedtls", "gperftools"]]),
            "@MBEDTLS@": _native("mbedtls"),
            "@GPERFTOOLS@": _native("gperftools"),
            "@CYCLES@": "\n".join([
                "%s => &.{ %s }," % ("else" if key == "default" else "." + key, _quoted(impls))
                for key, impls in CYCLES.items()
            ]),
            "@CYCLES_FLAGS@": _quoted(CYCLES_FLAGS),
        },
    )
    entries = [ctx.actions.declare_file(out + name) for name in _ENTRIES]
    archive = ctx.actions.declare_file(out + "grpc-lite-" + VERSION + ".tar.gz")
    index = ctx.actions.declare_file(out + "sources.json")
    ctx.actions.write(index, json.encode({
        "paths": PACKAGE_PATHS,
        "required": [mod.root for mod in MODULES.values()] + [p.source for p in programs() + sdk_tests()],
        "sources": [f.path for f in ctx.files.srcs],
        "zig": ZIG_VERSION,
    }))
    args = ctx.actions.args()
    args.add(ctx.file.driver)
    args.add("package")
    args.add(index)
    args.add(archive)
    args.add(template)
    args.add(manifest)
    ctx.actions.run(
        executable = "/usr/bin/python3",
        arguments = [args],
        env = {"PATH": TOOLS_PATH},
        inputs = ctx.files.srcs + [index, template, manifest, ctx.file.driver],
        outputs = entries + [archive],
        mnemonic = "ExportZigPackage",
    )
    return [
        DefaultInfo(files = depset(entries + [archive])),
        OutputGroupInfo(archive = depset([archive]), install = depset(entries)),
    ]

_package = rule(
    implementation = _render,
    attrs = {
        "template": attr.label(allow_single_file = True),
        "driver": attr.label(allow_single_file = True),
        "srcs": attr.label_list(allow_files = True),
    },
)

def zig_export(name):
    """Declare the package, its archive and tracked-file comparison inputs at //."""
    exclude = [_HELPERS, "**/*.pb.zig", "**/*.pyc", "**/BUILD.bazel", "**/BUILD"]
    for cache in [".zig-cache", "zig-pkg", "zig-out", "bazel-*", "__pycache__"]:
        exclude.append("**/" + cache + "/**")
    paths = [p for p in PACKAGE_PATHS if p not in _ENTRIES]
    driver = "build/export/package.py"
    _package(
        name = name,
        template = "build/export/build.zig.in",
        driver = driver,
        srcs = native.glob(paths + [p + "/**" for p in paths], exclude = exclude, allow_empty = True),
        visibility = ["//visibility:public"],
    )
    native.filegroup(
        name = name + "_tracked",
        srcs = native.glob(_ENTRIES + [_HELPERS], allow_empty = True),
        visibility = ["//export:__pkg__"],
    )
    native.exports_files([driver], visibility = ["//export:__pkg__"])

def _command(ctx):
    exe = ctx.actions.declare_file(ctx.label.name)
    files = ctx.files.package + [ctx.file.driver] + ctx.files.tracked
    archive = [f for f in ctx.files.package if f.basename.endswith(".tar.gz")][0]
    ctx.actions.write(exe, """#!/bin/sh
set -eu
root="${RUNFILES_DIR:-$0.runfiles}/%s"
exec /usr/bin/python3 "$root/%s" %s "$root/%s" "$@"
""" % (ctx.workspace_name, ctx.file.driver.short_path, ctx.attr.mode, archive.short_path), is_executable = True)
    return [DefaultInfo(executable = exe, runfiles = ctx.runfiles(files = files))]

_attrs = {
    "package": attr.label(default = "//:zig_export"),
    "driver": attr.label(default = "//:build/export/package.py", allow_single_file = True),
    "tracked": attr.label_list(),
    "mode": attr.string(mandatory = True),
}
export_test = rule(implementation = _command, attrs = _attrs, test = True)
export_update = rule(implementation = _command, attrs = _attrs, executable = True)
