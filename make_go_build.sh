#!/bin/bash
set -e


print_makefile(){
  local binary_path="$1"
  local build_cmd="$2"
  
  include_suffixes=(
    .go
    go.mod
    go.sum
  )
  s="$(printf "%-$((${#include_suffixes[@]}-1))s")"
  grep_include="$(printf "(%s${s// /|%s})" "${include_suffixes[@]//./\\.}")"

  printf 'SOURCES = \\\n'
  find ../* -type f | grep -E "$grep_include" | sort -u | sed -e 's/^/\t/g' -e 's/$/ \\/g'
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
  local binary_path="$1"
  local build_cmd="$2"
  shift 2
  
  make "$binary_path" "$@" -f <(
    print_makefile "$binary_path" "$build_cmd"
  )
}

main(){
  local go_mod_path="$1"  # go 程序的项目路径（模块路径）
  local binary_path="$2"  # 相对于模块路径的生成二进制的路径
  local build_cmd="$3"  # 编译命令（调用 go build）
  shift 3
  
  cd "$go_mod_path"
  make_build "$binary_path" "$build_cmd" "$@"
}

main "$@"

