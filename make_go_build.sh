#!/bin/bash
set -e


cmd_depends_d(){
  local go_mod_paths="$1"
  
  include_suffixes=(
    .go
    go.mod
    go.sum
  )
  s="$(printf "%-$((${#include_suffixes[@]}-1))s")"
  grep_include="$(printf "(%s${s// /|%s})" "${include_suffixes[@]//./\\.}")"
  
  local IFS=";"
  for go_mod_path in $go_mod_paths; do
    find "$go_mod_path" -type f | grep -E "$grep_include" | sort -u | sed -e 's/^/\t/g' -e 's/$/ \\/g'
  done
}

cmd_depends(){
  local workdir="$1"  # 编译的工作路径
  local go_mod_paths="$2"  # 需要检测变动的 go 程序的所有模块路径（相对于当前路径，第一个为 . 表示工作路径本身），用分号隔开
  
  local relative_go_mod_paths=""
  cd "$workdir"
  local IFS=";"
  for go_mod_path in $go_mod_paths; do
    relative_go_mod_paths="${relative_go_mod_paths}${workdir}/${go_mod_path};"
  done
  relative_go_mod_paths="${relative_go_mod_paths%?}"
  cmd_depends_d "$relative_go_mod_paths"
}

cmd_print_d(){
  local go_mod_paths="$1"  # 需要检测变动的 go 程序的所有模块路径（相对于当前路径，第一个为 . 表示工作路径本身），用分号隔开
  local binary_path="$2"  # 生成二进制的路径（相对于当前路径）
  local build_cmd="$3"  # 编译命令（调用 go build）

  printf 'SOURCES = \\\n'
  cmd_depends_d "$go_mod_paths"
  printf "\t\$(NULL)\n"
  printf '\n'
  
  # make all
  printf 'all: %s\n' "$binary_path"
  printf '\n'
  
  # make bianry
  printf "%s: \$(SOURCES)\n" "$binary_path"
  printf '\t%s' "$build_cmd"
  printf '\n'
}

cmd_print() {
  local workdir="$1"  # 编译的工作路径
  local go_mod_paths="$2"  # 需要检测变动的 go 程序的所有模块路径（相对于工作路径，第一个为 . 表示工作路径本身），用分号隔开
  local binary_path="$3"  # 生成二进制的路径（相对于工作路径）
  local build_cmd="$4"  # 编译命令（调用 go build）

  cd "$workdir"
  cmd_print_d "$go_mod_paths" "$binary_path" "$build_cmd"
}

cmd_build(){
  local workdir="$1"  # 编译的工作路径
  local go_mod_paths="$2"  # 需要检测变动的 go 程序的所有模块路径（相对于工作路径，第一个为 . 表示工作路径本身），用分号隔开
  local binary_path="$3"  # 生成二进制的路径（相对于工作路径）
  local build_cmd="$4"  # 编译命令（调用 go build）
  shift 4

  cd "$workdir"
  make "$binary_path" "$@" -f <(
    cmd_print_d "$go_mod_paths" "$binary_path" "$build_cmd"
  )
}


cmd_help(){
  printf 'Usage: %s COMMAND

Commands:
  build
  print
  depends
  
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

