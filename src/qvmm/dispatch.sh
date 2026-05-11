#!/bin/bash
set -e

# Stage 2 command dispatch.

qvmm_dispatch(){
  local cmd="$1"
  # Keep identical behavior to legacy: shift by 1, suppress errors.
  shift 1 2>/dev/null || true
  [ "$cmd" == "" ] && cmd=help
  [ "$cmd" == "-h" ] || [ "$cmd" == "--help" ] && cmd=help
  if ! type "cmd_$cmd" >/dev/null 2>&1; then
    cmd_help
    return 1
  fi
  "cmd_${cmd}" "$@"
}
