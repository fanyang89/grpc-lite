load(":recipe.bzl", "SOURCES")

def _source(ctx):
    lib = SOURCES[ctx.attr.library]
    if ctx.getenv("PROBE_FORBID_OPTIONAL") == "1" and lib.optional:
        fail("disabled dependency requested: " + ctx.attr.library)
    ctx.download(lib.url, "source.tar.gz", sha256 = lib.sha256)
    ctx.file("BUILD.bazel", 'exports_files(["source.tar.gz"])\n')

source = repository_rule(implementation = _source, attrs = {"library": attr.string(mandatory = True)})
