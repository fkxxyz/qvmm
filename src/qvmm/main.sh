#!/bin/bash
set -e

# qvmm internal entrypoint (Stage 2)
#
# Design goals:
# - Keep CLI behavior stable.
# - Provide a module tree under src/qvmm.
# - Allow incremental extraction of commands/libs from the legacy monolith.

qvmm_resolve_repo_root(){
  if [ -n "${SHELLDIR:-}" ]; then
    return 0
  fi
  local script_dir
  script_dir="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
  # src/qvmm/main.sh -> repo root is ../..
  SHELLDIR="$(readlink -f "$script_dir/../..")"
}

qvmm_guard_root(){
  if [ "$UID" == "0" ]; then
    if [ "${1:-}" != "mkfs" ] && [ "${1:-}" != "fsck0" ]; then
      echo "not allowed execution as root" >&2
      exit 1
    fi
  fi
}

qvmm_bootstrap(){
  qvmm_resolve_repo_root
  qvmm_guard_root "${1:-}"

  # Global associative state used by legacy code
  declare -gA vm_status

  # Stage 2: source the legacy monolith first, then allow extracted modules to
  # override/replace definitions.
  source "$SHELLDIR/src/qvmm/legacy/monolith.sh"

  # Load shared libraries.
  
  # Future: extracted modules will be sourced here.
  source "$SHELLDIR/src/qvmm/lib/util.sh"
  source "$SHELLDIR/src/qvmm/lib/log.sh"
  source "$SHELLDIR/src/qvmm/commands/help.sh"
  source "$SHELLDIR/src/qvmm/commands/basic.sh"
  source "$SHELLDIR/src/qvmm/dispatch.sh"
}

qvmm_main(){
  qvmm_bootstrap "$@"
  qvmm_dispatch "$@"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  qvmm_main "$@"
fi
