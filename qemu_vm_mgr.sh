#!/bin/bash
set -e

cmd_hello(){
  printf 'hello world: %s\n' "$1"
}

cmd_help(){
  printf 'Usage: %s COMMAND

Commands:
  hello
  help
' "$0"
}

main(){
  local cmd="$1"
  shift 2>/dev/null || true
  [ "$cmd" == "" ] && cmd=help  # default command
  [ "$cmd" == "-h" ] || [ "$cmd" == "--help" ] && cmd=help
  if ! type "cmd_$cmd" >/dev/null 2>&1; then
    cmd_help
    return 1
  fi
  cmd_$cmd "$@"
}

main "$@"

