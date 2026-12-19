"""Public Zig modules. Native imports come from the native recipe table."""

def _module(root, imports, feature = "raw"):
    return struct(root = root, imports = imports, feature = feature)

MODULES = {
    "grpc_lite": _module("src/root.zig", ["xev", "nanozlog", "grpc_lite_options"]),
    "grpc_lite_async": _module("src/async_client.zig", ["grpc_lite"]),
    "grpc_lite_protobuf": _module("src/protobuf_adapter.zig", ["grpc_lite", "protobuf"], "typed"),
    "grpc_lite_protobuf_async": _module("src/protobuf_async_client.zig", [
        "grpc_lite",
        "grpc_lite_async",
        "grpc_lite_protobuf",
    ], "typed"),
}

def validate_modules():
    available = {"xev": "raw", "nanozlog": "raw", "grpc_lite_options": "raw", "protobuf": "typed"}
    for name, mod in MODULES.items():
        if name in available or mod.feature not in ["raw", "typed"]:
            fail("Invalid module declaration: " + name)
        seen = {}
        for dep in mod.imports:
            if dep not in available or dep in seen:
                fail("%s: unknown, cyclic or duplicate import %s" % (name, dep))
            if mod.feature == "raw" and available[dep] == "typed":
                fail("%s: raw module imports optional %s" % (name, dep))
            seen[dep] = True
        available[name] = mod.feature
