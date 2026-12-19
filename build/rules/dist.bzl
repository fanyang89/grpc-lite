"""Assemble the release tree with externally supplied Git provenance."""

load("//:build/defs/features.bzl", "configuration")
load("//:build/defs/sources.bzl", "VERSION", "ZIG_VERSION")
load("//:build/rules/tools.bzl", "TOOLS", "action_env")

def _transpiled_c_impl(ctx):
    cfg = configuration(ctx)
    if cfg.tls != "none" or cfg.gperftools or cfg.tcmalloc or cfg.tsan or cfg.ubsan:
        fail("transpiled C requires cleartext without profiling or sanitizers")
    out = ctx.actions.declare_directory(ctx.label.name)
    ctx.actions.run(
        executable = "/bin/bash",
        arguments = [
            ctx.file._script.path,
            "--assemble",
            out.path,
            ctx.file.runtime.path,
            ctx.file.plugin.path,
            ctx.info_file.path,
            VERSION,
            ZIG_VERSION,
            cfg.arch + "-linux-gnu",
        ],
        inputs = [ctx.file._script, ctx.file._target, ctx.file.runtime, ctx.file.plugin, ctx.info_file],
        outputs = [out],
        env = action_env(ctx),
        mnemonic = "GrpcTranspiledC",
    )
    return [DefaultInfo(files = depset([out]))]

transpiled_c = rule(
    implementation = _transpiled_c_impl,
    attrs = dict(
        TOOLS,
        runtime = attr.label(allow_single_file = [".c"], mandatory = True),
        plugin = attr.label(allow_single_file = [".c"], mandatory = True),
        _script = attr.label(default = "//:tools/transpile_c.sh", allow_single_file = True),
        _target = attr.label(default = "//:tools/transpiled_c_target.sh", allow_single_file = True),
    ),
)
