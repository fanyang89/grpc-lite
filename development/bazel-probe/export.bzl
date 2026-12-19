"""Render all variants, regardless of the selected native target."""

load(":graph.bzl", "LINKS", "MODULES", "OPTIONS", "VERSION")
load(":recipe.bzl", "GRPC_NATIVE", "LIBRARIES", "ZIG_SOURCES")

def _strings(values):
    return "&.{" + ", ".join([json.encode(v) for v in values]) + "}"

def _module_graph():
    sections = {False: [], True: []}
    for name, (path, imports, typed) in MODULES.items():
        lines = sections[typed]
        lines.append('const %s = b.addModule("%s", .{ .root_source_file = b.path("%s"), .target = target, .optimize = optimize, .link_libc = true });' % (name, name, path))
        for dep in imports:
            if not dep.endswith("_bindings"):
                lines.append('%s.addImport("%s", %s);' % (name, dep, dep))
    return {
        "@BASE@": "\n".join(sections[False]),
        "@TYPED@": "\n".join(sections[True]),
        "@LINKS@": "\n".join(['grpc_lite.linkSystemLibrary("%s", .{});' % s for s in LINKS]),
    }

def _export(ctx):
    grpc = ctx.attr.grpc
    prefix = "grpc/" if grpc else ""
    script = ctx.actions.declare_file(prefix + "build.zig")
    manifest = ctx.actions.declare_file(prefix + "build.zig.zon")
    helper = ctx.actions.declare_file(prefix + "native.zig")
    outputs = [script, manifest, helper]
    deps = []
    libraries = []
    inputs = LIBRARIES
    if grpc:
        inputs = GRPC_NATIVE | {"nanozlog": ZIG_SOURCES["nanozlog"], "protobuf": ZIG_SOURCES["protobuf"]}
        deps.append('.libxev = .{ .path = "vendor/libxev" },')
        options = ctx.actions.declare_file(prefix + "grpc_options.zig")
        ctx.actions.write(options, OPTIONS)
        outputs.append(options)
    for name, lib in inputs.items():
        optional = "true" if lib.optional else "false"
        deps.append(".%s = .{ .url = %s, .hash = %s, .lazy = %s }," % (
            name,
            json.encode(lib.url),
            json.encode(lib.zig_hash),
            optional,
        ))
        if name in ZIG_SOURCES:
            continue
        libraries.append(".{ .name = %s, .optional = %s, .args = %s, .archive = %s, .header = %s, .include = %s, .generated = %s, .links = %s }," % (
            json.encode(name),
            optional,
            _strings(lib.args),
            json.encode(lib.archive),
            json.encode(lib.header),
            json.encode(lib.include),
            json.encode(lib.generated),
            _strings(lib.links),
        ))
    ctx.actions.expand_template(
        template = ctx.file.template,
        output = helper,
        substitutions = {"@LIBRARIES@": "\n".join(libraries)},
    )
    ctx.actions.expand_template(
        template = ctx.file.entry,
        output = script,
        substitutions = _module_graph() if grpc else {},
    )
    ctx.actions.write(manifest, """
.{
    .name = .%s,
    .version = "%s",
    .minimum_zig_version = "0.17.0",
    .fingerprint = %s,
    .dependencies = .{ %s },
    .paths = .{ "build.zig", "build.zig.zon", "native.zig", "compile.sh", %s },
}
""" % (
        "grpc_lite" if grpc else "cares_probe",
        VERSION if grpc else "0.0.1",
        "0xa8480adad018cc05" if grpc else "0xebee83b411a90a0d",
        "\n".join(deps),
        '"src", "vendor", "tools", "grpc_options.zig"' if grpc else '"root.zig"',
    ))
    return [DefaultInfo(files = depset(outputs))]

export_package = rule(
    implementation = _export,
    attrs = {
        "template": attr.label(default = ":build.zig.in", allow_single_file = True),
        "entry": attr.label(default = ":probe.zig.in", allow_single_file = True),
        "grpc": attr.bool(),
    },
)
