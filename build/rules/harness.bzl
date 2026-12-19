"""Execute the existing lifecycle and profiler assertions under bazel test."""

load("//:build/defs/features.bzl", "configuration")

def _run(ctx):
    exe = ctx.actions.declare_file(ctx.label.name)
    script = ctx.file.script
    program = ctx.file.program
    extra = ""
    if ctx.attr.profile:
        cfg = configuration(ctx)
        if not cfg.gperftools:
            fail("the profiler environment test requires --config=profile")
        extra = ' "$TEST_TMPDIR/profiles" ' + json.encode(cfg.tcmalloc)
    ctx.actions.write(exe, """#!/bin/bash
set -eu
cd "$TEST_SRCDIR/$TEST_WORKSPACE"
mkdir -p "$TEST_TMPDIR/profiles"
exec bash "%s" "$PWD/%s"%s
""" % (script.short_path, program.short_path, extra), is_executable = True)
    runfiles = ctx.runfiles(files = [script, program]).merge(ctx.attr.program[DefaultInfo].default_runfiles)
    return [DefaultInfo(executable = exe, runfiles = runfiles)]

harness_test = rule(
    implementation = _run,
    test = True,
    attrs = {
        "script": attr.label(allow_single_file = True, mandatory = True),
        "program": attr.label(allow_single_file = True, mandatory = True),
        "profile": attr.bool(),
    },
)
