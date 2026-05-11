#!/bin/bash
set -e

qvmm_die(){
  echo "$*" >&2
  return 1
}

qvmm_require_file(){
  local path="$1"
  [ -f "$path" ] || qvmm_die "no such file: $path"
}
