#!/usr/bin/env bats

set -euo pipefail

SCHEME_FILE="${BATS_TEST_DIRNAME}/../../examples/schemes/vm_scheme_it_alpine.json"

setup() {
  export SCHEME="$SCHEME_FILE"

  # Ensure no stale VMs from previous runs remain for this scheme path.
  # The scheme uses ${SHELLDIR} in its .path, so we need eval expansion.
  # IMPORTANT: In this bats file, ${SHELLDIR} would otherwise expand to the
  # directory of the bats binary. We must set it to the repo root.
  SHELLDIR="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  scheme_json="$(cat "$SCHEME")"
  vm_path_raw="$(jq -r '.path' <<< "$scheme_json")"
  eval "vm_path=\"$vm_path_raw\""
  rm -rf "$vm_path"/vm-it-* >/dev/null 2>&1 || true

  # Unique VM name per test run to avoid collisions.
  # Also, in case a previous run crashed before teardown, retry until the
  # generated name is not already present.
  for _ in {1..20}; do
    VM_NAME="it-$RANDOM-$RANDOM"
    if [ "$(./qvmm exist "$VM_NAME" 2>/dev/null || echo 0)" = "0" ]; then
      break
    fi
  done

  # Ensure dependencies are present (fast sanity check).
  ./qvmm check >/dev/null

  # Ensure no stale VMs from previous runs are still running.
  ./qvmm killall -9 >/dev/null 2>&1 || true

  # qvmm uses socat for monitor/serial connections (even if this test doesn't).
  command -v socat >/dev/null 2>&1
}

teardown() {
  export SCHEME="$SCHEME_FILE"

  # Try graceful stop first, then force kill.
  ./qvmm stop "$VM_NAME" >/dev/null 2>&1 || true

  # Wait a bit for graceful shutdown.
  for _ in {1..20}; do
    if ./qvmm isrunning "$VM_NAME" >/dev/null 2>&1; then
      if [ "$(./qvmm isrunning "$VM_NAME" 2>/dev/null || echo 0)" = "0" ]; then
        break
      fi
    else
      break
    fi
    sleep 0.2
  done

  ./qvmm kill "$VM_NAME" >/dev/null 2>&1 || true
  ./qvmm remove -fy "$VM_NAME" >/dev/null 2>&1 || true
}

wait_for_ssh() {
  local tries="$1"
  local sleep_s="$2"
  local i
  for ((i=1; i<=tries; i++)); do
    if ./qvmm ssh_cmd "$VM_NAME" true >/dev/null 2>&1; then
      return 0
    fi
    sleep "$sleep_s"
  done
  return 1
}

print_debug_info() {
  echo "--- qvmm list ---" >&2
  ./qvmm list >&2 || true
  echo "--- qvmm cmdline ---" >&2
  ./qvmm cmdline "$VM_NAME" >&2 || true
  echo "--- VM dir ---" >&2
  vm_dir="$(./qvmm path "$VM_NAME" 2>/dev/null || true)"
  echo "$vm_dir" >&2
  if [ -n "$vm_dir" ]; then
    if [ -f "$vm_dir/qemu.exit" ]; then
      echo "--- qemu.exit ---" >&2
      cat "$vm_dir/qemu.exit" >&2 || true
    fi
    if [ -f "$vm_dir/qemu.log" ]; then
      echo "--- qemu.log (last 200 lines) ---" >&2
      tail -n 200 "$vm_dir/qemu.log" >&2 || true
    fi
  fi
}

@test "build -> create -> run -> ssh -> stop" {
  export SCHEME="$SCHEME_FILE"

  run ./qvmm build
  if [ "$status" -ne 0 ]; then
    echo "$output" >&2
  fi
  [ "$status" -eq 0 ]

  run ./qvmm create "$VM_NAME"
  if [ "$status" -ne 0 ]; then
    echo "$output" >&2
  fi
  [ "$status" -eq 0 ]

  run ./qvmm run "$VM_NAME"
  if [ "$status" -ne 0 ]; then
    echo "$output" >&2
  fi
  [ "$status" -eq 0 ]

  # SSH may take a while until networking + sshd are ready.
  if ! wait_for_ssh 60 1; then
    print_debug_info
    false
  fi

  run ./qvmm ssh_cmd "$VM_NAME" "cat /etc/os-release"
  if [ "$status" -ne 0 ]; then
    echo "$output" >&2
    print_debug_info
  fi
  [ "$status" -eq 0 ]
  [[ "$output" == *"Alpine"* ]]

  run ./qvmm stop "$VM_NAME"
  if [ "$status" -ne 0 ]; then
    echo "$output" >&2
    print_debug_info
  fi
  [ "$status" -eq 0 ]
}
