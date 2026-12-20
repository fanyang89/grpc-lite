#!/usr/bin/env bash
# Serialize changes to the checkout's Bazel output paths.
set -euo pipefail
phase_start=$SECONDS
phase=debug
next_phase() {
    printf '[check] %s: %ds\n' "$phase" "$((SECONDS - phase_start))"
    phase=$1
    phase_start=$SECONDS
}

mise run build
mise run test
mise run test-async
next_phase safe
mise run build-release-safe
mise run test-release-safe
bazel test --nocache_test_results --config=safe --test_timeout=30 //:async
next_phase cpp-consumer
tests/consumer/run_cpp.sh

next_phase sanitizers
mise run test-tsan
mise run test-ubsan

next_phase tls
bazel test --nocache_test_results --config=mbedtls --config=safe //:core
mise run test-tls
mise run test-tls-release-safe
mise run test-tls-tsan
mise run test-tls-ubsan

next_phase allocators
mise run test-gperftools
bazel test --nocache_test_results --config=profile --define=tcmalloc=false //:core //:gperftools_test //:profile_env_test
bazel test --nocache_test_results --define=tcmalloc=true //:core //:gperftools_test

next_phase interop
scripts/interop.sh
tests/official/run_unary.sh
INTEROP_SERVER_MODE=task tests/official/run_unary.sh
tests/official/run_tls.sh
INTEROP_SERVER_MODE=task tests/official/run_tls.sh
tests/official/run_http2.sh
python3 -B -m unittest discover -s tests/official -p test_http2_edge_runner.py
tests/official/run_http2_edge.sh
next_phase complete
