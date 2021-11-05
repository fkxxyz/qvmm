#!/bin/bash
set -e


print_makefile(){
  local go_mod_paths="$1"
  local binary_path="$2"
  local build_cmd="$3"
  
  include_suffixes=(
    .go
    go.mod
    go.sum
  )
  s="$(printf "%-$((${#include_suffixes[@]}-1))s")"
  grep_include="$(printf "(%s${s// /|%s})" "${include_suffixes[@]//./\\.}")"

  printf 'SOURCES = \\\n'
  local IFS=";"
  for go_mod_path in $go_mod_paths; do
    find "$go_mod_path" -type f | grep -E "$grep_include" | sort -u | sed -e 's/^/\t/g' -e 's/$/ \\/g'
  done
  # shellcheck disable=SC2016
  printf '\t$(NULL)\n'
  printf '\n'
  
  # make all
  printf 'all: %s\n' "$binary_path"
  printf '\n'
  
  # make bianry
  # shellcheck disable=SC2016
  printf '%s: $(SOURCES)\n' "$binary_path"
  printf '\t%s' "$build_cmd"
  printf '\n'
}

make_build(){
  local go_mod_paths="$1"
  local binary_path="$2"
  local build_cmd="$3"
  shift 3
  
  make "$binary_path" "$@" -f <(
    print_makefile "$go_mod_paths" "$binary_path" "$build_cmd"
  )
}

main(){
  local workdir="$1"  # 编译的工作路径
  local go_mod_paths="$2"  # 需要检测变动的 go 程序的所有模块路径（相对于工作路径，第一个为 . 表示工作路径本身），用分号隔开
  local binary_path="$3"  # 生成二进制的路径（相对于工作路径）
  local build_cmd="$4"  # 编译命令（调用 go build）
  shift 4
  
  cd "$workdir"
  make_build "$go_mod_paths" "$binary_path" "$build_cmd" "$@"
}

main "$@"

