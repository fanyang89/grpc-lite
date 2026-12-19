"""Stage the CMake package without modifying the user's installation prefix."""

def _install(ctx):
    files = []
    for src in ctx.files.srcs:
        path = "lib/cmake/grpc_lite/" + src.basename if src.extension == "cmake" else src.short_path
        dest = ctx.actions.declare_file(path)
        ctx.actions.symlink(output = dest, target_file = src)
        files.append(dest)
    return [DefaultInfo(files = depset(files))]

install_headers = rule(implementation = _install, attrs = {"srcs": attr.label_list()})
