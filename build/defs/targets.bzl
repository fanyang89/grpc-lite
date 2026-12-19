"""Executable and test roots shared by Bazel and the standalone checkout."""

RAW = ["grpc_lite"]
TASK = RAW + ["grpc_lite_async", "zio"]
TYPED = RAW + ["grpc_lite_protobuf", "demo_proto"]
ASYNC_TYPED = TASK + ["grpc_lite_protobuf_async", "demo_proto"]

def _program(label, source, imports, test = "", run = "", install = ""):
    return struct(label = label, source = source, imports = imports, test = test, run = run, install = install)

def programs():
    result = [
        _program("public_api_test", "tests/public_api_test.zig", RAW, test = "public-api"),
        _program("protobuf_codegen_test", "tests/protobuf_codegen_test.zig", ["demo_proto"], test = "protobuf-integration"),
        _program("protobuf_adapter_test", "tests/protobuf_adapter_test.zig", TYPED, test = "protobuf-adapter"),
        _program("official_proto_test", "tests/official/protobuf_test.zig", ["grpc_testing"], test = "official-protobuf"),
        _program("interop_client_test", "tests/official/interop_client.zig", RAW + ["grpc_testing"], test = "interop-client-parser"),
        _program("protobuf_async_client_test", "tests/protobuf_async_client_test.zig", ASYNC_TYPED + ["grpc_lite_protobuf"], test = "protobuf-async-client"),
        _program("grpc-lite-streaming-lifecycle", "examples/streaming_lifecycle.zig", RAW, run = "run-streaming-lifecycle"),
        _program("grpc-lite-cpp-e2e-server", "tests/cpp_e2e_server.zig", RAW, install = "install-cpp-e2e-server"),
    ]
    for suffix in ["client", "server", "stream", "lifecycle"]:
        name = "async_" + suffix
        result.append(_program(name + "_test", "tests/" + name + "_test.zig", TASK, test = name))
    for peer in ["client", "server"]:
        result.extend([
            _program("grpc-lite-echo-" + peer, "examples/echo_" + peer + ".zig", TYPED),
            _program("grpc-lite-benchmark-" + peer, "benchmarks/" + peer + ".zig", TYPED),
            _program("benchmark_" + peer + "_test", "benchmarks/" + peer + ".zig", TYPED, test = "benchmark-server-parser" if peer == "server" else "benchmark-client"),
            _program("grpc-lite-interop-" + peer, "tests/official/interop_" + peer + ".zig", RAW + ["grpc_testing"], install = "streaming-soak-peer" if peer == "server" else ""),
            _program("grpc-lite-task-interop-" + peer, "tests/official/task_interop_" + peer + ".zig", TASK + ["grpc_lite_protobuf_async", "grpc_testing"], install = "task-interop-" + peer),
        ])
    for example in ["unary_client", "stream_client", "server", "typed"]:
        result.append(_program(
            "zio-" + example.replace("_", "-"),
            "examples/zio_" + example + ".zig",
            ASYNC_TYPED if example == "typed" else TASK,
            run = "run-zio-" + example.removesuffix("_client"),
        ))
    return result

def sdk_tests():
    result = []
    for src in [
        "c_api_smoke.c",
        "cpp_c_api_smoke.cc",
        "cpp_native_api_test.cc",
        "cpp_client_stream_allocation_test.cc",
        "grpcpp_facade_test.cc",
        "grpcpp_streaming_facade_test.cc",
        "grpcpp_generated_test.cc",
        "grpcpp_generated_server_test.cc",
    ]:
        generated = src.startswith("grpcpp_generated_")
        stub = src == "cpp_client_stream_allocation_test.cc"
        copts = []
        if stub:
            copts = ["-fexceptions", "-fno-assume-sane-operator-new"]
        elif generated or src == "grpcpp_streaming_facade_test.cc":
            copts = ["-fno-exceptions"]
        result.append(struct(
            name = src.split(".")[0].replace("_", "-"),
            source = "tests/" + src,
            generated = generated,
            stub = stub,
            copts = copts,
        ))
    return result
