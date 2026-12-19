#!/usr/bin/env bash
set -euo pipefail

project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work_dir="$project_root/.zig-cache/official"
zig_server_port=${ZIG_TLS_SERVER_PORT:-0}
go_server_port=${GO_TLS_SERVER_PORT:-0}
certificate="$project_root/src/testdata/localhost-cert.pem"
private_key="$project_root/src/testdata/localhost-key.pem"
cases=(empty_unary large_unary client_streaming server_streaming ping_pong empty_stream)
server_mode=${INTEROP_SERVER_MODE:-callback}
case_runner=()
case "$server_mode" in
  callback)
    cases+=(cancel_after_begin cancel_after_first_response)
    server_binary=grpc-lite-interop-server
    client_binary=grpc-lite-interop-client
    peer_description=grpc-lite
    ;;
  task)
    server_binary=grpc-lite-task-interop-server
    client_binary=grpc-lite-task-interop-client
    peer_description='grpc-lite task (one zio executor)'
    work_dir="$work_dir/task-tls"
    case_runner=(/usr/bin/timeout --kill-after=2s "${INTEROP_CASE_TIMEOUT_SECONDS:-30}s")
    cases+=(special_status_message unimplemented_method unimplemented_service
      custom_metadata status_code_and_message cancel_after_begin
      cancel_after_first_response timeout_on_sleeping_server)
    ;;
  *) printf 'invalid INTEROP_SERVER_MODE: %s\n' "$server_mode" >&2; exit 2 ;;
esac
client_cases=("${cases[@]}")
if [[ "$server_mode" == task ]]; then
  client_cases+=(half_duplex concurrent_duplex task_cancellation)
fi
peer_pid=
peer_log=
peer_port=
peer_host=127.0.0.1

stop_peer() {
  if [[ -n "$peer_pid" ]]; then
    kill "$peer_pid" 2>/dev/null || true
    wait "$peer_pid" 2>/dev/null || true
    peer_pid=
  fi
}

read_peer_port() {
  local port
  port=$(sed -nE 's/.*interop server listening on (127\.0\.0\.1|0\.0\.0\.0|\[::1?\]):([0-9]+)$/\2/p' "$peer_log" | tail -n 1)
  [[ "$port" =~ ^[0-9]{1,5}$ ]] || return 1
  ((10#$port > 0 && 10#$port <= 65535)) || return 1
  printf '%s\n' "$port"
}

wait_for_peer() {
  local port
  for _ in {1..100}; do
    if ! kill -0 "$peer_pid" 2>/dev/null; then
      printf 'peer exited before accepting TLS connections\n' >&2
      cat "$peer_log" >&2
      return 1
    fi
    if port=$(read_peer_port) && (exec 3<>"/dev/tcp/$peer_host/$port") 2>/dev/null; then
      peer_port=$port
      exec 3>&-
      exec 3<&-
      return 0
    fi
    sleep 0.05
  done
  printf 'timed out waiting for TLS peer readiness\n' >&2
  cat "$peer_log" >&2
  return 1
}

run_case() {
  local direction=$1
  local test_case=$2
  shift 2
  printf '[ RUN  ] %-24s %s\n' "$test_case" "$direction"
  if "${case_runner[@]}" "$@"; then
    printf '[ PASS ] %-24s %s\n' "$test_case" "$direction"
  else
    printf '[ FAIL ] %-24s %s\n' "$test_case" "$direction" >&2
    cat "$peer_log" >&2
    return 1
  fi
}

main() {
  trap stop_peer EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  bash "$project_root/tests/official/run_tls_test.sh"
  local hosts=(127.0.0.1 ::1) modes=(true false) host_args=()
  if [[ ${1:-} == --ipv6-cleartext ]]; then
    hosts=(::1)
    modes=(false)
  elif [[ "$server_mode" == task ]]; then
    hosts=(127.0.0.1)
    modes=(true)
  fi
  mkdir -p "$work_dir"
  local bin="$project_root/zig-out/bin"
  if [[ ${GRPC_LITE_BUILD_SYSTEM:-zig} == bazel ]]; then
    local opts=()
    if [[ ${modes[0]} == true ]]; then opts+=(--config=openssl); fi
    # Keep the binaries stable if a cleartext run starts during peer setup.
    (cd "$project_root" && bazel build "${opts[@]}" \
      --platform_suffix=-tls-interop --symlink_prefix="$work_dir/bazel-tls-" \
      "//:$server_binary" "//:$client_binary")
    bin="$work_dir/bazel-tls-bin"
  elif [[ "$server_mode" == task ]]; then
    (cd "$project_root" && zig build task-interop-server task-interop-client -Dzio=true -Dtls=true)
  else
    (cd "$project_root" && zig build -Dtls="${modes[0]}")
  fi
  (cd "$project_root/tests/official" && \
    go build -mod=readonly -o "$work_dir/grpc-go-interop-client" google.golang.org/grpc/interop/client && \
    go build -mod=readonly -o "$work_dir/grpc-go-interop-server" google.golang.org/grpc/interop/server)

  certificate="$project_root/src/testdata/ipv6-cert.pem"
  for peer_host in "${hosts[@]}"; do
    if [[ "$server_mode" == callback ]]; then host_args=(--host="$peer_host"); fi
    for tls_mode in "${modes[@]}"; do
      peer_log="$work_dir/grpc-lite-tls-server.log"
      "$bin/$server_binary" \
        --port="$zig_server_port" \
        "${host_args[@]}" \
        --use_tls="$tls_mode" \
        --tls_cert_file="$certificate" \
        --tls_key_file="$private_key" >"$peer_log" 2>&1 &
      peer_pid=$!
      wait_for_peer
      for test_case in "${cases[@]}"; do
        run_case "grpc-go client -> grpc-lite server ($peer_host TLS=$tls_mode)" "$test_case" \
          "$work_dir/grpc-go-interop-client" \
          --server_host="$peer_host" \
          --server_port="$peer_port" \
          --server_host_override=localhost \
          --test_case="$test_case" \
          --use_tls="$tls_mode" \
          --use_test_ca=true \
          --ca_file="$certificate"
      done
      stop_peer

      peer_log="$work_dir/grpc-go-tls-server.log"
      GRPC_GO_LOG_SEVERITY_LEVEL=info "$work_dir/grpc-go-interop-server" \
        --port="$go_server_port" \
        --use_tls="$tls_mode" \
        --tls_cert_file="$certificate" \
        --tls_key_file="$private_key" >"$peer_log" 2>&1 &
      peer_pid=$!
      wait_for_peer
      for test_case in "${client_cases[@]}"; do
        run_case "grpc-lite client -> grpc-go server ($peer_host TLS=$tls_mode)" "$test_case" \
          "$bin/$client_binary" \
          --server_host="$peer_host" \
          --server_port="$peer_port" \
          --test_case="$test_case" \
          --use_tls="$tls_mode" \
          --ca_file="$certificate"
      done
      stop_peer
    done
  done
  if [[ ${1:-} == --ipv6-cleartext ]]; then return 0; fi
  peer_host=127.0.0.1
  certificate="$project_root/src/testdata/localhost-cert.pem"
  # Mutual TLS: distinct server and client trust roots, both RPC directions.
  mtls="$project_root/src/testdata/mtls"
  (cd "$project_root/tests/official" && go build -mod=readonly -o "$work_dir/mtls-peer" ./mtls_peer)
  peer_log="$work_dir/grpc-lite-mtls-server.log"
  "$bin/$server_binary" \
    --port="${ZIG_TLS_SERVER_PORT:-0}" --use_tls=true \
    --tls_cert_file="$certificate" --tls_key_file="$private_key" \
    --client_ca_file="$mtls/ca.pem" >"$peer_log" 2>&1 &
  peer_pid=$!
  wait_for_peer
  zig_server_port=$peer_port
  run_case "grpc-go client -> $peer_description mTLS server" empty_unary \
    "$work_dir/mtls-peer" --address="localhost:$zig_server_port" \
    --ca="$certificate" --cert="$mtls/client.pem" --key="$mtls/client-key.pem"
  for identity in missing untrusted expired; do
    identity_args=()
    case "$identity" in
      untrusted) identity_args=(--cert="$certificate" --key="$private_key") ;;
      expired) identity_args=(--cert="$mtls/expired-client.pem" --key="$mtls/client-key.pem") ;;
    esac
    if "$work_dir/mtls-peer" --address="localhost:$zig_server_port" --ca="$certificate" "${identity_args[@]}"; then
      printf 'unexpected acceptance of %s client identity\n' "$identity" >&2
      exit 1
    fi
    printf '[ PASS ] rejected %s client identity\n' "$identity"
  done
  stop_peer
  peer_log="$work_dir/grpc-go-mtls-server.log"
  "$work_dir/mtls-peer" --server --address="127.0.0.1:${GO_TLS_SERVER_PORT:-0}" \
    --ca="$mtls/ca.pem" --cert="$certificate" --key="$private_key" >"$peer_log" 2>&1 &
  peer_pid=$!
  wait_for_peer
  go_server_port=$peer_port
  for test_case in "${client_cases[@]}"; do
    run_case "$peer_description mTLS client -> grpc-go server" "$test_case" \
      "$bin/$client_binary" \
      --server_host=127.0.0.1 --server_port="$go_server_port" \
      --test_case="$test_case" --use_tls=true --ca_file="$certificate" \
      --tls_cert_file="$mtls/client.pem" --tls_key_file="$mtls/client-key.pem"
  done
  stop_peer
  printf 'All %s TLS and mTLS interop cases passed.\n' "$server_mode"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
